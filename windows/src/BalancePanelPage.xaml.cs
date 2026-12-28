using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace ApiBalancePet;

/// <summary>The account cards, used both in a window and inside the bar's flyout.</summary>
public sealed partial class BalancePanelPage : Page
{
    private AppModel? model;
    private Action? openSettings;

    public BalancePanelPage() => InitializeComponent();

    public void Configure(AppModel model, Action openSettings, bool showHeader)
    {
        this.model = model;
        this.openSettings = openSettings;
        RefreshButton.Visibility = showHeader ? Visibility.Visible : Visibility.Collapsed;
        model.AccountsChanged += (_, _) => Reload();
        model.PropertyChanged += (_, e) =>
        {
            if (e.PropertyName is nameof(AppModel.MenuBarState) or nameof(AppModel.MenuBarAccountId)) Reload();
        };
        Reload();
    }

    public void Reload()
    {
        if (model is null) return;
        var rows = model.States.Where(s => s.Account.Enabled)
            .Select(s => new AccountRow(s.Account, s, s.Account.Id == model.Settings.MenuBarAccountId))
            .ToList();
        AccountList.ItemsSource = null;
        AccountList.ItemsSource = rows;
        var empty = rows.Count == 0;
        EmptyState.Visibility = empty ? Visibility.Visible : Visibility.Collapsed;
        ListScroller.Visibility = empty ? Visibility.Collapsed : Visibility.Visible;
        UpdatedText.Text = UpdatedTextFor(rows);
    }

    internal static string UpdatedTextFor(IEnumerable<AccountRow> rows)
    {
        var times = rows.Select(r => r.State?.Snapshot?.FetchedAt).Where(t => t is not null).ToList();
        return times.Count == 0 ? "尚未刷新" : "上次更新 " + AmountText.Time(times.Max()!.Value);
    }

    private void RefreshAll_Click(object sender, RoutedEventArgs e) => model?.RefreshAll();

    private void Settings_Click(object sender, RoutedEventArgs e) => openSettings?.Invoke();

    /// <summary>Closes only the balance card. The floating pill and background refresh keep running; the app itself is quit from the pill's right-click menu.</summary>
    private void Quit_Click(object sender, RoutedEventArgs e)
    {
        // Page.Window (the WinUI property) is the host window; Window is also the name of the WinUI type here.
        this.Window?.Close();
    }
}
