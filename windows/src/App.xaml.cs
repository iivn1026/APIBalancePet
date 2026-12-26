using Microsoft.UI.Xaml;
using System.Reflection;

namespace ApiBalancePet;

public partial class App : Application
{
    private SettingsWindow? settingsWindow;
    private BarWindow? bar;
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
        bar = new BarWindow(model, () => ShowSettings());
        Log("stage: bar constructed");
        bar.Activate();
        Log("stage: bar activated");
        model.Start();
        Log("stage: started");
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
        if (bar is not null) bar.Close();
        Exit();
    }
}
