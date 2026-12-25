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
        // Results arrive through MenuBarState; rebuild the cards so they show the new numbers.
        model.PropertyChanged += (_, e) =>
        {
            if (e.PropertyName == nameof(AppModel.MenuBarState)) Reload();
            else if (e.PropertyName == nameof(AppModel.MenuBarAccountId)) Reload();
        };
        Reload();
    }

    /// Newest result time across the visible accounts.
    private static string UpdatedTextFor(IEnumerable<AccountRow> rows)
    {
        var times = rows.Select(r => r.State?.Snapshot?.FetchedAt).Where(t => t is not null).ToList();
        return times.Count == 0 ? "尚未刷新" : "上次更新 " + AmountText.Time(times.Max()!.Value);
    }

    public void Reload()
    {
        if (model is null) return;
        var rows = model.States.Where(s => s.Account.Enabled)
            .Select(s => new AccountRow(s.Account, s, s.Account.Id == model.Settings.MenuBarAccountId))
            .ToList();
        // The rows are immutable snapshots; rebind them so a refresh shows new numbers.
        AccountList.ItemsSource = null;
        AccountList.ItemsSource = rows;
        var empty = rows.Count == 0;
        EmptyState.Visibility = empty ? Visibility.Visible : Visibility.Collapsed;
        ListScroller.Visibility = empty ? Visibility.Collapsed : Visibility.Visible;
        UpdatedText.Text = UpdatedTextFor(rows);
    }

    private void RefreshAll_Click(object sender, RoutedEventArgs e) => model?.RefreshAll();

    private void Settings_Click(object sender, RoutedEventArgs e)
    {
        openSettings?.Invoke();
        DismissRequested?.Invoke(this, EventArgs.Empty);
    }

    private void Quit_Click(object sender, RoutedEventArgs e) => ((App)Application.Current).Quit();
}
