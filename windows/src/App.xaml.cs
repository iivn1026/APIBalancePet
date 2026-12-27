using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using System.Reflection;

namespace ApiBalancePet;

public partial class App : Application
{
    private SettingsWindow? settingsWindow;
    private LayeredPill? pill;
    private AppModel? model;

    /// Shared app state for windows that need it (bound in XAML via App.Current).
    public static AppModel? Instance => (Current as App)?.model;

    public App()
    {
        // A failure between here and the first frame surfaces as a bare XAML crash; keep the
        // details where the next run can read them.
        AppDomain.CurrentDomain.UnhandledException += (_, e) =>
            Log("unhandled: " + e.ExceptionObject);
        // WinUI surfaces exceptions thrown on the UI thread here before terminating.
        UnhandledException += (_, e) => Log("xaml unhandled: " + e.Exception);
        Log($"starting {typeof(App).Assembly.GetName().Version} on {Environment.OSVersion}");
        try
        {
            InitializeComponent();
        }
        catch (Exception error)
        {
            Log("InitializeComponent: " + error);
        }
    }

    internal static void Log(string text)
    {
        try
        {
            var folder = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "APIBalancePet");
            Directory.CreateDirectory(folder);
            File.AppendAllText(Path.Combine(folder, "crash.log"), $"{DateTimeOffset.Now:O} {text}\n");
        }
        catch
        {
            // Logging must never be the reason the app fails.
        }
    }

    protected override void OnLaunched(LaunchActivatedEventArgs args)
    {
        try
        {
            Launch(args);
        }
        catch (Exception error)
        {
            Log("OnLaunched: " + error);
            throw;
        }
    }

    private void Launch(LaunchActivatedEventArgs args)
    {
        var arguments = Environment.GetCommandLineArgs();
        Log("launch args: " + string.Join(" ", arguments.Skip(1)));
        var preview = arguments.Contains("--preview");
        uiThread = DispatcherQueue.GetForCurrentThread();
        Log("stage: ui queue " + (uiThread is null ? "missing" : "captured"));
        model = new AppModel(preview);
        Log("stage: model created, accounts=" + model.States.Count);
        if (preview) model.SeedPreview();
        pill = new LayeredPill();
        // Left click opens the balance panel; right click shows the same items as a Win32 popup menu.
        pill.Clicked += () => Post(ShowPanel);
        pill.RightClicked += () => Post(ShowPillMenu);
        pill.Moved += (x, y) => Post(() => model.SaveBarPosition(x, y));
        pill.SurfaceChanged += () => Post(OnPillSurfaceChanged);
        PlacePill();
        model.PropertyChanged += (_, _) => Post(UpdatePill);
        model.AccountsChanged += (_, _) => Post(UpdatePill);
        model.Start();
        // EXPERIMENT: ask the pill to re-present itself 4 seconds after launch to test whether timing matters.
        _ = Task.Delay(4000).ContinueWith(_ => Post(() => pill?.Repaint()));
        Log("stage: started");
    }

    /// <summary>The UI thread's queue, captured once at launch. Event handlers run on other threads (pill thread,
    /// thread pool for Moved) where GetForCurrentThread returns null, and dispatching must not depend on that.</summary>
    private DispatcherQueue uiThread = null!;

    /// <summary>Runs work on the UI thread from any thread; never throws back into the pill's message loop.</summary>
    private void Post(Action work)
    {
        var queue = uiThread ?? DispatcherQueue.GetForCurrentThread();
        if (queue is null || !queue.TryEnqueue(() => work())) Log("dispatch dropped: no queue for " + work.Method.Name);
    }

    /// <summary>Sizes the pill for its text and puts it where the user left it, or bottom right.</summary>
    private void PlacePill()
    {
        if (pill is null || model is null) return;
        var text = PillText.From(model.MenuBarState);
        pill.Render(text);
        var saved = model.Settings.Bar;
        var (x, y) = PillPlacement.Resolve(text.Width, PillPlacement.Height, saved is null ? null : (saved.X, saved.Y), WorkAreas());
        pill.PlaceAt(x, y, text.Width);
        App.Log($"pill: placed at {x},{y} width {text.Width}; saved={(saved is null ? "none" : $"{saved.X},{saved.Y}")}; work={string.Join(" ", WorkAreas().Select(a => $"{a.Left},{a.Top},{a.Right},{a.Bottom}"))}");
    }

    /// <summary>Work areas of every attached screen in pixels, primary first, taskbars excluded.</summary>
    private static List<(int Left, int Top, int Right, int Bottom)> WorkAreas()
    {
        var areas = new List<(int, int, int, int)>();
        var info = new MONITORINFO { cbSize = System.Runtime.InteropServices.Marshal.SizeOf<MONITORINFO>() };
        // Only the monitor handle is needed; the ref rect and the other parameters are declared because the
        // delegate requires them, and left unnamed so the compiler does not warn about them being unused.
        EnumDisplayMonitors(0, 0, (monitor, _, ref _, _) =>
        {
            if (GetMonitorInfoW(monitor, ref info))
            {
                var work = info.rcWork;
                var entry = (work.Left, work.Top, work.Right, work.Bottom);
                if ((info.dwFlags & 1 /* MONITORINFOF_PRIMARY */) != 0) areas.Insert(0, entry);
                else areas.Add(entry);
            }
            return true;
        }, 0);
        return areas;
    }

    /// <summary>
    /// Re-checks the remembered position after anything that can change the screen layout or replace what is
    /// on screen (Explorer restart, unlock, display settings). A saved spot inside a current work area is kept
    /// as is; one that no longer is gets moved into the nearest work area.
    /// </summary>
    private void OnPillSurfaceChanged()
    {
        if (pill is null || model is null) return;
        var saved = model.Settings.Bar;
        if (saved is null) { PlacePill(); return; }
        var text = PillText.From(model.MenuBarState);
        var (x, y) = PillPlacement.Resolve(text.Width, PillPlacement.Height, (saved.X, saved.Y), WorkAreas());
        if ((int)Math.Round(saved.X) == x && (int)Math.Round(saved.Y) == y)
        {
            App.Log($"pill: surface reset, position unchanged at {x},{y}");
            pill.Repaint();
            return;
        }
        App.Log($"pill: surface reset, moved from {saved.X},{saved.Y} to {x},{y} work={string.Join(" ", WorkAreas().Select(a => $"{a.Left},{a.Top},{a.Right},{a.Bottom}"))}");
        pill.Restore(x, y);
    }

    private void UpdatePill()
    {
        if (pill is null || model is null) return;
        var next = PillText.From(model.MenuBarState);
        pill.Render(next);
        // The amount growing from "—" to "24.84 USD" widens the pill. Keep it where the user left it; only the
        // default bottom-right spot slides left so it stays clear of the screen edge.
        if (model.Settings.Bar is null) pill.Slide(next.Width);
    }

    private void ShowPanel()
    {
        model?.RefreshAll();
        if (model is null) return;
        if (panel is null || panel.Content is not BalancePanelPage)
        {
            var page = new BalancePanelPage();
            page.Configure(model, ShowSettings, showHeader: true);
            panel = new Window { Title = "API 余额", Content = page };
            panel.Closed += (_, _) => panel = null;
            panel.AppWindow.Resize(new Windows.Graphics.SizeInt32(380, 520));
        }
        panel.Activate();
    }

    private Window? panel;

    private void ShowPillMenu()
    {
        // A WinUI flyout needs a laid-out anchor element and the app has no main window, so the menu is
        // the native Win32 one, shown over the pill.
        var menu = CreatePopupMenu();
        if (menu == 0) { App.Log("pill: could not create the menu"); return; }
        AppendMenuW(menu, 0, (nuint)RefreshCommand, "立即刷新");
        AppendMenuW(menu, 0, (nuint)SettingsCommand, "设置…");
        AppendMenuW(menu, 2 /* MF_SEPARATOR */, 0, null);
        AppendMenuW(menu, 0, (nuint)QuitCommand, "退出");
        GetCursorPos(out var at);
        // The owner window (the pill) made itself foreground on the right-click before handing over, which is
        // what lets the menu close when the user clicks elsewhere, as a tray menu does.
        var picked = TrackPopupMenuEx(menu, 0x0100 /* TPM_RETURNCMD */ | 0x0080 /* TPM_NONOTIFY */, at.X, at.Y, pillHwndForMenu, 0);
        PostMessageW(pillHwndForMenu, 0 /* WM_NULL */, 0, 0);
        DestroyMenu(menu);
        App.Log($"pill: menu picked {picked}");
        switch (picked)
        {
            case RefreshCommand: model?.RefreshAll(); break;
            case SettingsCommand: ShowSettings(); break;
            case QuitCommand: Quit(); break;
        }
    }

    private const int RefreshCommand = 0x1001;
    private const int SettingsCommand = 0x1002;
    private const int QuitCommand = 0x1003;

    private nint pillHwndForMenu => pill?.Handle ?? 0;

    public void ShowSettings()
    {
        if (model is null) return;
        if (settingsWindow is null)
        {
            settingsWindow = new SettingsWindow(model);
            settingsWindow.Closed += (_, _) => settingsWindow = null;
        }
        settingsWindow.Activate();
    }

    public void Quit()
    {
        model?.Dispose();
        pill?.Dispose();
        Exit();
    }

    private delegate bool MonitorEnumProc(nint monitor, nint dc, ref LayeredPill.Rect rect, nint data);

    [System.Runtime.InteropServices.StructLayout(System.Runtime.InteropServices.LayoutKind.Sequential)]
    private struct MONITORINFO
    {
        public int cbSize;
        public LayeredPill.Rect rcMonitor;
        public LayeredPill.Rect rcWork;
        public uint dwFlags;
    }

    [System.Runtime.InteropServices.StructLayout(System.Runtime.InteropServices.LayoutKind.Sequential)]
    private struct NativePoint { public int X, Y; }

    [System.Runtime.InteropServices.DllImport("user32.dll")]
    private static extern bool EnumDisplayMonitors(nint dc, nint clip, MonitorEnumProc callback, nint data);

    [System.Runtime.InteropServices.DllImport("user32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode, EntryPoint = "GetMonitorInfoW")]
    private static extern bool GetMonitorInfoW(nint monitor, ref MONITORINFO info);

    [System.Runtime.InteropServices.DllImport("user32.dll")]
    private static extern nint CreatePopupMenu();

    [System.Runtime.InteropServices.DllImport("user32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)]
    private static extern bool AppendMenuW(nint menu, uint flags, nuint id, string? text);

    [System.Runtime.InteropServices.DllImport("user32.dll")]
    private static extern int TrackPopupMenuEx(nint menu, uint flags, int x, int y, nint owner, nint parameters);

    [System.Runtime.InteropServices.DllImport("user32.dll")]
    private static extern bool DestroyMenu(nint menu);

    [System.Runtime.InteropServices.DllImport("user32.dll")]
    private static extern bool GetCursorPos(out NativePoint point);

    [System.Runtime.InteropServices.DllImport("user32.dll")]
    private static extern bool PostMessageW(nint hwnd, uint message, nint wParam, nint lParam);
}

