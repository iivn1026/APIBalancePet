using Microsoft.UI.Xaml;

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
        InitializeComponent();
        Resources.MergedDictionaries.Add(new ResourceDictionary());
    }

    protected override void OnLaunched(LaunchActivatedEventArgs args)
    {
        var arguments = Environment.GetCommandLineArgs();
        var preview = arguments.Contains("--preview");
        model = new AppModel(preview);
        if (preview) model.SeedPreview();
        bar = new BarWindow(model, () => ShowSettings());
        bar.Activate();
        model.Start();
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
