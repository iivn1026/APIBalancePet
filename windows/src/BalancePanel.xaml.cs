using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace ApiBalancePet;

/// <summary>Balance details: one card per account with amount, status and model usage.</summary>
public sealed partial class BalancePanel : UserControl
{
    private AppModel? model;
    private Action? openSettings;

    public BalancePanel() => InitializeComponent();

    public event EventHandler? DismissRequested;

    public void Configure(AppModel model, Action openSettings, bool showHeader)
    {
        this.model = model;
        this.openSettings = openSettings;
        RefreshButton.Visibility = showHeader ? Visibility.Visible : Visibility.Collapsed;
        model.AccountsChanged += (_, _) => Reload();
        Reload();
    }

    public void Reload()
    {
        if (model is null) return;
        AccountList.ItemsSource = null;
        var states = model.States.Where(s => s.Account.Enabled).ToList();
        AccountList.ItemsSource = states;
        var empty = states.Count == 0;
        EmptyState.Visibility = empty ? Visibility.Visible : Visibility.Collapsed;
        ListScroller.Visibility = empty ? Visibility.Collapsed : Visibility.Visible;
        var latest = states.Select(s => s.Snapshot?.FetchedAt).Where(t => t is not null).Max();
        UpdatedText.Text = latest is null ? "尚未刷新" : "上次更新 " + AmountText.Time(latest.Value);
        model.PropertyChanged += (_, e) =>
        {
            if (e.PropertyName != nameof(AppModel.MenuBarState)) return;
            var times = model.States.Select(s => s.Snapshot?.FetchedAt).Where(t => t is not null).ToList();
            UpdatedText.Text = times.Count == 0 ? "尚未刷新" : "上次更新 " + AmountText.Time(times.Max()!.Value);
        };
    }

    private void RefreshAll_Click(object sender, RoutedEventArgs e) => model?.RefreshAll();

    private void Settings_Click(object sender, RoutedEventArgs e)
    {
        openSettings?.Invoke();
        DismissRequested?.Invoke(this, EventArgs.Empty);
    }

    private void Quit_Click(object sender, RoutedEventArgs e) => ((App)Application.Current).Quit();
}
