using System.Globalization;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Windows.Graphics;

namespace ApiBalancePet;

/// <summary>
/// Connection editor in two tabs (connections, refresh). Edits stay in a draft until Save,
/// which validates every field and reports all problems at once.
/// </summary>
public sealed partial class SettingsWindow : Window
{
    private readonly AppModel model;
    private AppSettings draft = new();
    private Guid? selection;
    private bool loading = true;
    private readonly Dictionary<(Guid Id, string Unit), (string Daily, string Monthly)> budgetDrafts = [];

    public SettingsWindow(AppModel model)
    {
        InitializeComponent();
        this.model = model;
        Title = "连接设置";
        AppWindow.Resize(new Windows.Graphics.SizeInt32(780, 620));
        if (Branding.IconPath.Length > 0) AppWindow.SetIcon(Branding.IconPath);
        Reload();
    }

    /// Raised after settings are saved.
    public event EventHandler? Saved;

    private Account? Selected => selection is null ? null : draft.Accounts.FirstOrDefault(a => a.Id == selection);

    private void Reload()
    {
        loading = true;
        draft = model.Draft();
        budgetDrafts.Clear();
        if (selection is null || draft.Accounts.All(a => a.Id != selection)) selection = draft.Accounts.FirstOrDefault()?.Id;
        IntervalBox.Value = draft.IntervalSeconds;
        UsageSwitch.IsOn = draft.ShowsUsage;
        PeriodPanel.Visibility = draft.ShowsUsage ? Visibility.Visible : Visibility.Collapsed;
        PeriodRadio.SelectedIndex = (int)draft.UsagePeriod;
        LoadEditor();
        RefreshList();
        SetErrors([]);
        SavedBar.IsOpen = false;
        loading = false;
        UpdateButtons();
    }

    private List<SelectionItem> Rows() => draft.Accounts
        .Select(a => new SelectionItem(a, new AccountRow(a, model.States.FirstOrDefault(s => s.Account.Id == a.Id),
                                                         a.Id == draft.MenuBarAccountId)))
        .ToList();

    private void RefreshList()
    {
        var selected = selection;
        var rows = Rows();
        loading = true;
        AccountList.ItemsSource = null;
        AccountList.ItemsSource = rows;
        AccountList.SelectedItem = rows.FirstOrDefault(r => r.Account.Id == selected);
        loading = false;
        RemoveButton.IsEnabled = selected is not null;
    }

    private void LoadEditor()
    {
        var previous = loading;
        loading = true;
        try { PopulateEditor(); }
        finally { loading = previous; }
    }

    private void PopulateEditor()
    {
        var account = Selected;
        EditorFields.Visibility = account is null ? Visibility.Collapsed : Visibility.Visible;
        EditorPlaceholder.Visibility = account is null ? Visibility.Visible : Visibility.Collapsed;
        if (account is null) return;
        NameBox.Text = account.Name;
        AddressBox.Text = account.Address;
        PathBox.Text = account.ApiPath;
        KeyBox.Password = account.Key;
        EnabledSwitch.IsOn = account.Enabled;
        MenuBarSwitch.IsOn = account.Id == draft.MenuBarAccountId;
        ThresholdBox.Value = (double)account.Threshold;
        UpdateProviderHint(account);
        var unit = model.States.FirstOrDefault(s => s.Account.Id == account.Id)?.Snapshot?.Unit.Trim().ToUpperInvariant();
        var units = account.Budgets.Keys.Concat(new[] { "USD", "CNY" }).Distinct().ToList();
        if (!string.IsNullOrEmpty(unit) && !units.Contains(unit)) units.Add(unit);
        BudgetUnit.ItemsSource = units;
        BudgetUnit.SelectedItem = unit ?? account.Budgets.Keys.FirstOrDefault() ?? (account.IsDeepSeek ? "CNY" : "USD");
        LoadBudget();
    }

    private void UpdateProviderHint(Account account)
    {
        DeepSeekHint.Visibility = account.IsDeepSeek ? Visibility.Visible : Visibility.Collapsed;
        RouterHint.Visibility = Providers.Resolve(account.Address, account.ApiPath).Id == "openrouter"
            ? Visibility.Visible : Visibility.Collapsed;
    }

    private void LoadBudget()
    {
        if (Selected is not { } account || BudgetUnit.SelectedItem is not string unit) return;
        var limits = account.Budget(unit);
        if (!budgetDrafts.TryGetValue((account.Id, unit), out var values))
            values = (limits.Daily?.ToString(CultureInfo.CurrentCulture) ?? "",
                limits.Monthly?.ToString(CultureInfo.CurrentCulture) ?? "");
        DailyBox.Text = values.Daily;
        MonthlyBox.Text = values.Monthly;
        NotificationNotice.Text = limits.Enabled && !model.Notifications.Available
            ? "系统通知不可用，余额卡片仍会展示预算提醒。" : "";
    }

    private void BudgetUnit_Changed(object sender, SelectionChangedEventArgs e)
    {
        if (loading) return;
        loading = true;
        LoadBudget();
        loading = false;
    }

    private static decimal? ParseLimit(string value)
    {
        if (string.IsNullOrWhiteSpace(value)) return null;
        return decimal.TryParse(value.Trim(), NumberStyles.AllowDecimalPoint, CultureInfo.CurrentCulture, out var limit)
            ? limit : -1;
    }

    private void Budget_Changed(object sender, TextChangedEventArgs e)
    {
        if (loading || Selected is not { } account || BudgetUnit.SelectedItem is not string unit) return;
        budgetDrafts[(account.Id, unit)] = (DailyBox.Text, MonthlyBox.Text);
        var limits = new BudgetLimits(ParseLimit(DailyBox.Text), ParseLimit(MonthlyBox.Text));
        if (limits.Daily == null && limits.Monthly == null) account.Budgets.Remove(unit);
        else account.Budgets[unit] = limits;
        MarkEdited();
    }

    /// Writes editor controls back into the selected account.
    private void PushEditor()
    {
        var account = Selected;
        if (account is null) return;
        account.Name = NameBox.Text.Trim();
        account.Address = AddressBox.Text.Trim();
        account.ApiPath = PathBox.Text.Trim();
        UpdateProviderHint(account);
        if (KeyBox.Password != account.Key) account.Key = KeyBox.Password;
        account.Enabled = EnabledSwitch.IsOn;
        if (ThresholdBox.Value is double threshold and >= 0) account.Threshold = (decimal)threshold;
    }

    private void MarkEdited()
    {
        if (loading) return;
        SetErrors([]);
        SavedBar.IsOpen = false;
        UpdateButtons();
    }

    private void UpdateButtons()
    {
        var changed = !Same(draft, model.Settings);
        SaveButton.IsEnabled = changed;
        RevertButton.IsEnabled = changed;
    }

    /// Structural comparison; keys are compared after a DPAPI round-trip so re-encryption noise is ignored.
    private static bool Same(AppSettings a, AppSettings b)
    {
        if (a.IntervalSeconds != b.IntervalSeconds || a.ShowsUsage != b.ShowsUsage || a.UsagePeriod != b.UsagePeriod ||
            a.MenuBarAccountId != b.MenuBarAccountId || a.Accounts.Count != b.Accounts.Count) return false;
        for (var i = 0; i < a.Accounts.Count; i++)
        {
            var x = a.Accounts[i];
            var y = b.Accounts[i];
            if (x.Id != y.Id || x.Name != y.Name || x.Address != y.Address || x.ApiPath != y.ApiPath ||
                x.Threshold != y.Threshold || x.Enabled != y.Enabled || x.Key != y.Key ||
                x.Budgets.Count != y.Budgets.Count || x.Budgets.Any(pair => y.Budget(pair.Key) != pair.Value))
                return false;
        }
        return true;
    }

    private void SetErrors(IEnumerable<string> errors)
    {
        var list = errors.ToList();
        ErrorList.ItemsSource = list.Select(text => new ErrorItem(text)).ToList();
        StatusText.Text = list.Count > 0 ? $"有 {list.Count} 处需要修正。" : "";
    }

    // MARK: Events

    private void AccountList_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (loading || AccountList.SelectedItem is not SelectionItem item) return;
        loading = true;
        PushEditor();
        selection = item.Account.Id;
        LoadEditor();
        loading = false;
        RemoveButton.IsEnabled = true;
    }

    private void Draft_Changed(object sender, RoutedEventArgs e)
    {
        if (loading) return;
        PushEditor();
        RefreshList();
        MarkEdited();
    }

    private void Key_Changed(object sender, RoutedEventArgs e)
    {
        if (loading) return;
        if (Selected is { } account) account.Key = KeyBox.Password;
        MarkEdited();
    }

    private void Reveal_Toggled(object sender, RoutedEventArgs e) =>
        KeyBox.PasswordRevealMode = RevealSwitch.IsOn ? PasswordRevealMode.Visible : PasswordRevealMode.Hidden;

    private void Threshold_Changed(NumberBox sender, NumberBoxValueChangedEventArgs args)
    {
        if (loading) return;
        if (Selected is { } account && ThresholdBox.Value >= 0) account.Threshold = (decimal)ThresholdBox.Value;
        MarkEdited();
    }

    private void Interval_Changed(NumberBox sender, NumberBoxValueChangedEventArgs args)
    {
        if (loading || double.IsNaN(IntervalBox.Value)) return;
        draft.IntervalSeconds = (int)IntervalBox.Value;
        MarkEdited();
    }

    private void Usage_Toggled(object sender, RoutedEventArgs e)
    {
        if (loading) return;
        draft.ShowsUsage = UsageSwitch.IsOn;
        PeriodPanel.Visibility = UsageSwitch.IsOn ? Visibility.Visible : Visibility.Collapsed;
        MarkEdited();
    }

    private void Period_Changed(object sender, SelectionChangedEventArgs e)
    {
        if (loading || PeriodRadio.SelectedIndex < 0) return;
        draft.UsagePeriod = (UsagePeriod)PeriodRadio.SelectedIndex;
        MarkEdited();
    }

    private void MenuBar_Toggled(object sender, RoutedEventArgs e)
    {
        if (loading) return;
        if (MenuBarSwitch.IsOn && Selected is { } account)
            draft.MenuBarAccountId = account.Id;
        else if (Selected is { } current && draft.MenuBarAccountId == current.Id)
            draft.MenuBarAccountId = null;
        RefreshList();
        MarkEdited();
    }

    private void AddAccount_Click(object sender, RoutedEventArgs e) =>
        Add(new Account { Name = $"连接 {draft.Accounts.Count + 1}" });

    private void AddDeepSeek_Click(object sender, RoutedEventArgs e) => Add(AccountPresets.DeepSeek("DeepSeek"));

    private void AddOpenRouter_Click(object sender, RoutedEventArgs e) => Add(AccountPresets.OpenRouter("OpenRouter"));

    private void Add(Account account)
    {
        PushEditor();
        var name = account.Name;
        var index = 2;
        while (draft.Accounts.Any(a => a.Name == account.Name)) account.Name = $"{name} {index++}";
        if (!draft.Accounts.Any(a => a.Id == draft.MenuBarAccountId)) draft.MenuBarAccountId = account.Id;
        draft.Accounts.Add(account);
        selection = account.Id;
        LoadEditor();
        RefreshList();
        MarkEdited();
    }

    private void RemoveAccount_Click(object sender, RoutedEventArgs e)
    {
        if (Selected is not { } account) return;
        draft.Accounts.Remove(account);
        if (draft.MenuBarAccountId == account.Id) draft.MenuBarAccountId = draft.Accounts.FirstOrDefault()?.Id;
        selection = draft.Accounts.FirstOrDefault()?.Id;
        LoadEditor();
        RefreshList();
        MarkEdited();
    }

    private void Revert_Click(object sender, RoutedEventArgs e) => Reload();

    private void Save_Click(object sender, RoutedEventArgs e)
    {
        PushEditor();
        var errors = SettingsValidator.Errors(draft.Accounts, draft.IntervalSeconds, draft.MenuBarAccountId);
        if (errors.Count > 0)
        {
            SetErrors(errors);
            return;
        }
        try
        {
            model.Save(draft);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException
                                          or System.Security.Cryptography.CryptographicException)
        {
            SetErrors(["保存失败，原有配置已保留：" + error.Message]);
            return;
        }
        SetErrors([]);
        draft = model.Draft();
        budgetDrafts.Clear();
        LoadEditor();
        RefreshList();
        SavedBar.IsOpen = true;
        Saved?.Invoke(this, EventArgs.Empty);
        UpdateButtons();
    }
}
