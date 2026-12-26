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
        model = new AppModel(preview);
        Log("stage: model created, accounts=" + model.States.Count);
        if (preview) model.SeedPreview();
        pill = new LayeredPill();
        // Left click opens the balance panel; the menu handles settings and quit.
        pill.Clicked += () => dispatcher.TryEnqueue(ShowPanel);
        pill.RightClicked += () => dispatcher.TryEnqueue(ShowPillMenu);
        pill.Moved += (x, y) => dispatcher.TryEnqueue(() => model.SaveBarPosition(x, y));
        PlacePill();
        model.PropertyChanged += (_, _) => dispatcher.TryEnqueue(UpdatePill);
        model.AccountsChanged += (_, _) => dispatcher.TryEnqueue(UpdatePill);
        model.Start();
        Log("stage: started");
    }

    private DispatcherQueue dispatcher => DispatcherQueue.GetForCurrentThread();

    /// <summary>Sizes the pill for its text and puts it where the user left it, or bottom right.</summary>
    private void PlacePill()
    {
        if (pill is null || model is null) return;
        var text = PillText.From(model.MenuBarState);
        pill.Render(text);
        var work = WorkArea();
        var saved = model.Settings.Bar;
        var x = saved is null ? work.Right - text.Width - 16 : (int)saved.X;
        var y = saved is null ? work.Bottom - 34 - 8 : (int)saved.Y;
        pill.PlaceAt(x, y, text.Width);
        App.Log($"pill: placed at {x},{y} width {text.Width}; saved={(saved is null ? "none" : $"{saved.X},{saved.Y}")}");
    }

    /// <summary>Primary monitor work area in pixels, excluding the taskbar.</summary>
    private static LayeredPill.Rect WorkArea()
    {
        var screen = GetDC(0);
        var width = GetDeviceCaps(screen, 8 /* HORZRES */);
        var height = GetDeviceCaps(screen, 10 /* VERTRES */);
        ReleaseDC(0, screen);
        var rect = new LayeredPill.Rect { Left = 0, Top = 0, Right = width, Bottom = height };
        var info = new LayeredPill.MonitorInfo { Size = System.Runtime.InteropServices.Marshal.SizeOf<LayeredPill.MonitorInfo>() };
        var monitor = MonitorFromRect(ref rect, 1 /* primary */);
        return monitor != 0 && GetMonitorInfo(monitor, ref info) ? info.Work : rect;
    }

    [System.Runtime.InteropServices.DllImport("user32.dll")]
    private static extern nint GetDC(nint hwnd);

    [System.Runtime.InteropServices.DllImport("user32.dll")]
    private static extern int ReleaseDC(nint hwnd, nint dc);

    [System.Runtime.InteropServices.DllImport("gdi32.dll")]
    private static extern int GetDeviceCaps(nint dc, int index);

    [System.Runtime.InteropServices.DllImport("user32.dll")]
    private static extern nint MonitorFromRect(ref LayeredPill.Rect rect, uint flags);

    [System.Runtime.InteropServices.DllImport("user32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode, EntryPoint = "GetMonitorInfoW")]
    private static extern bool GetMonitorInfo(nint monitor, ref LayeredPill.MonitorInfo info);

    private void UpdatePill()
    {
        if (pill is null || model is null) return;
        pill.Render(PillText.From(model.MenuBarState));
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
        var menu = new MenuFlyout();
        var refresh = new MenuFlyoutItem { Text = "立即刷新" };
        refresh.Click += (_, _) => model?.RefreshAll();
        var settings = new MenuFlyoutItem { Text = "设置…" };
        settings.Click += (_, _) => ShowSettings();
        var quit = new MenuFlyoutItem { Text = "退出" };
        quit.Click += (_, _) => Quit();
        menu.Items.Add(refresh);
        menu.Items.Add(settings);
        menu.Items.Add(new MenuFlyoutSeparator());
        menu.Items.Add(quit);
        var anchor = settingsWindow?.Content as FrameworkElement;
        if (anchor is not null) menu.ShowAt(anchor);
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
        model?.Dispose();
        pill?.Dispose();
        Exit();
    }
}
