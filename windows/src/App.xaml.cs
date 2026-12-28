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
        pill.MenuCommand += command => Post(() => OnMenuCommand(command));
        pill.Moved += (x, y) => Post(() => model.SaveBarPosition(x, y));
        pill.SurfaceChanged += () => Post(OnPillSurfaceChanged);
        PlacePill();
        model.PropertyChanged += (_, _) => Post(UpdatePill);
        model.AccountsChanged += (_, _) => Post(UpdatePill);
        model.Start();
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
            page.Configure(model, ShowSettings, showHeader: true, closeWindow: ClosePanel);
            panel = new Window { Title = "API 余额", Content = page };
            panel.Closed += (_, _) =>
            {
                // Only reached when the window was closed for real (app quitting); a normal close is intercepted.
                App.Log("panel closed for real");
                panel = null;
            };
            panel.AppWindow.Resize(new Windows.Graphics.SizeInt32(380, 520));
            // WinUI exits the process when its last window closes, and the pill is a Win32 tool window it does
            // not count. So closing the card (title-bar X or the footer button) is turned into hiding it: the
            // pill and background refresh keep running, and the card comes back with its state on the next click.
            // (Only while the pill exists: a process without it has nothing left to keep alive.)
            panel.AppWindow.Closing += (_, e) =>
            {
                if (quitting || pill is null) return;
                e.Cancel = true;
                panel?.AppWindow.Hide();
            };
        }
        panel.AppWindow.Show();
        panel.Activate();
    }

    private Window? panel;
    private bool quitting;

    /// <summary>Hides the balance card only; the pill and background refresh stay alive.</summary>
    private void ClosePanel() => panel?.AppWindow.Hide();

    /// <summary>
    /// Acts on the pill's right-click menu. The menu itself is shown on the pill's own window thread (see
    /// LayeredPill.ShowMenu); this runs back on the UI thread with the command id, or 0 if dismissed.
    /// </summary>
    private void OnMenuCommand(int command)
    {
        App.Log($"pill: menu command {command}");
        switch (command)
        {
            case LayeredPill.MenuRefresh: model?.RefreshAll(); break;
            case LayeredPill.MenuSettings: ShowSettings(); break;
            case LayeredPill.MenuQuit: Quit(); break;
        }
    }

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
        quitting = true;
        model?.Dispose();
        pill?.Dispose();
        pill = null;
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

    [System.Runtime.InteropServices.DllImport("user32.dll")]
    private static extern bool EnumDisplayMonitors(nint dc, nint clip, MonitorEnumProc callback, nint data);

    [System.Runtime.InteropServices.DllImport("user32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode, EntryPoint = "GetMonitorInfoW")]
    private static extern bool GetMonitorInfoW(nint monitor, ref MONITORINFO info);
}
