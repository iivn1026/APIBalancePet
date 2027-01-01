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
    private bool loading;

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
        if (selection is null || draft.Accounts.All(a => a.Id != selection)) selection ??= draft.Accounts.FirstOrDefault()?.Id;
        IntervalBox.Value = draft.IntervalSeconds;
        UsageSwitch.IsOn = draft.ShowsUsage;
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
        DeepSeekHint.Visibility = account.IsDeepSeek ? Visibility.Visible : Visibility.Collapsed;
    }

    /// Writes editor controls back into the selected account.
    private void PushEditor()
    {
        var account = Selected;
        if (account is null) return;
        account.Name = NameBox.Text.Trim();
        account.Address = AddressBox.Text.Trim();
        account.ApiPath = PathBox.Text.Trim();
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
                x.Threshold != y.Threshold || x.Enabled != y.Enabled || Credentials.Protect(x.Key) != Credentials.Protect(y.Key))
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

    private void AddAccount_Click(object sender, RoutedEventArgs e)
    {
        PushEditor();
        var account = new Account { Name = $"连接 {draft.Accounts.Count + 1}" };
        if (!draft.Accounts.Any(a => a.Id == draft.MenuBarAccountId)) draft.MenuBarAccountId = account.Id;
        draft.Accounts.Add(account);
        selection = account.Id;
        LoadEditor();
        RefreshList();
        MarkEdited();
    }

    /// Adds a ready-made DeepSeek connection: name, address and balance path filled in; only the API Key is left for the user.
    private void AddDeepSeek_Click(object sender, RoutedEventArgs e)
    {
        PushEditor();
        var name = "DeepSeek";
        if (draft.Accounts.Any(a => a.Name == name)) name = $"DeepSeek {draft.Accounts.Count + 1}";
        var account = AccountPresets.DeepSeek(name);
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
        SavedBar.IsOpen = true;
        Saved?.Invoke(this, EventArgs.Empty);
        UpdateButtons();
    }
}
