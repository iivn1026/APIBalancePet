using System.ComponentModel;
using System.Runtime.CompilerServices;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Media;

namespace ApiBalancePet;

public sealed class AccountState : INotifyPropertyChanged
{
    private BalanceSnapshot? snapshot;
    private string? error;
    private bool isLoading;
    private bool isStale;

    public AccountState(Account account) => Account = account;

    public event PropertyChangedEventHandler? PropertyChanged;

    public Account Account { get; set; }

    /// Set by the model so templates can tell whether this account feeds the bar.
    public AppModel? Owner { get; set; }

    public BalanceSnapshot? Snapshot
    {
        get => snapshot;
        set
        {
            snapshot = value;
            Raise();
            Raise(nameof(Primary));
            Raise(nameof(Secondary));
            Raise(nameof(Low));
            Raise(nameof(LowBadge));
            Raise(nameof(AmountBrush));
            Raise(nameof(Models));
            Raise(nameof(NoUsageNote));
        }
    }

    public string? Error
    {
        get => error;
        set { error = value; Raise(); Raise(nameof(Secondary)); Raise(nameof(ErrorText)); Raise(nameof(ErrorBadge)); }
    }

    public bool IsLoading
    {
        get => isLoading;
        set { isLoading = value; Raise(); Raise(nameof(LoadingBadge)); }
    }

    public bool IsStale
    {
        get => isStale;
        set { isStale = value; Raise(); Raise(nameof(Secondary)); Raise(nameof(ErrorText)); }
    }

    public bool HasError => !string.IsNullOrEmpty(error);

    public bool Low => snapshot is { Unlimited: false } s && s.Amount < Account.Threshold;

    /// Large amount line, or a placeholder.
    public string Primary => snapshot is null ? "—" : snapshot.Unlimited ? "不限额" : AmountText.MenuBar(snapshot.Amount, snapshot.Unit);

    public string Secondary
    {
        get
        {
            if (snapshot is { } s)
            {
                var kind = s.Kind switch
                {
                    BalanceKind.Wallet => "钱包余额",
                    BalanceKind.Quota => "Key 剩余额度",
                    _ => "订阅剩余额度",
                };
                return $"{kind} · {(IsStale ? "旧结果 " : "")}{AmountText.Time(s.FetchedAt)}";
            }
            return IsLoading ? "正在刷新…" : "尚未刷新";
        }
    }

    public string ErrorText => error is null ? "" : IsStale ? error + "（以下为旧结果）" : error;

    public Visibility ErrorBadge => HasError ? Visibility.Visible : Visibility.Collapsed;
    public Visibility LoadingBadge => IsLoading ? Visibility.Visible : Visibility.Collapsed;
    public Visibility LowBadge => Low ? Visibility.Visible : Visibility.Collapsed;
    public Visibility MenuBarBadge => Account.Id == Owner?.Settings.MenuBarAccountId ? Visibility.Visible : Visibility.Collapsed;

    public IReadOnlyList<ModelRow> Models =>
        snapshot?.Models.Select(m => new ModelRow(m)).ToList() ?? [];

    /// True for a DeepSeek connection with a balance loaded: its /user/balance endpoint returns no model usage.
    public Visibility NoUsageNote => Account.IsDeepSeek && snapshot is not null ? Visibility.Visible : Visibility.Collapsed;

    public Brush AmountBrush => Low
        ? new SolidColorBrush(Microsoft.UI.Colors.HotPink)
        : Application.Current.Resources.TryGetValue("TextFillColorPrimaryBrush", out var brush) && brush is Brush primary
            ? primary
            : new SolidColorBrush(Microsoft.UI.Colors.White);

    public void RaiseMenuBarBadge() => Raise(nameof(MenuBarBadge));

    private void Raise([CallerMemberName] string? name = null) =>
        PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(name));
}

/// A model row formatted for display.
public sealed class ModelRow(ModelUsage usage)
{
    public string Model { get; } = usage.Model;
    public string TokensText { get; } = AmountText.Tokens(usage.Tokens) + " tokens";
    public string CostText { get; } = AmountText.Cost(usage.ActualCost);
}

/// App state shared by the floating bar and the settings window.
public sealed class AppModel : INotifyPropertyChanged, IDisposable
{
    private readonly SettingsStore store = new();
    private readonly BalanceService service = new();
    private readonly DispatcherQueue dispatcher;
    private readonly bool preview;
    private System.Threading.Timer? timer;
    /// Per-account request numbers: one account's refresh never invalidates another account's answer.
    private readonly RefreshTracker refreshes = new();
    private AppSettings settings;

    public event PropertyChangedEventHandler? PropertyChanged;
    public event EventHandler? AccountsChanged;

    public AppModel(bool preview)
    {
        this.preview = preview;
        dispatcher = DispatcherQueue.GetForCurrentThread();
        settings = preview ? PreviewSettings() : store.Load();
        RebuildStates();
        if (!preview)
            timer = new System.Threading.Timer(_ => OnTimer(), null, Timeout.Infinite, Timeout.Infinite);
    }

    public IReadOnlyList<AccountState> States { get; private set; } = [];

    /// The account the bar shows; changes whenever the selection in settings changes.
    public Guid? MenuBarAccountId => settings.MenuBarAccountId;
    public AppSettings Settings => settings;
    public bool IsPreview => preview;

    public AccountState? MenuBarState =>
        States.FirstOrDefault(s => s.Account.Id == settings.MenuBarAccount?.Id) ?? States.FirstOrDefault();

    public void Start()
    {
        if (timer is null) return;
        Schedule();
        RefreshAll();
    }

    private void Schedule() =>
        timer?.Change(TimeSpan.FromSeconds(Math.Max(60, settings.IntervalSeconds)), Timeout.InfiniteTimeSpan);

    private void OnTimer()
    {
        foreach (var state in States) state.IsStale = state.Snapshot is not null;
        RefreshAll();
        Schedule();
    }

    public void RefreshAll()
    {
        if (preview) return;
        foreach (var state in States.Where(s => s.Account.Enabled).ToList())
            _ = RefreshAsync(state);
    }

    public async Task RefreshAsync(AccountState state)
    {
        if (preview) return;
        var account = state.Account;
        if (string.IsNullOrWhiteSpace(account.Address) || string.IsNullOrEmpty(account.ProtectedKey)) return;
        var current = refreshes.Begin(account.Id);
        dispatcher.TryEnqueue(() => state.IsLoading = true);
        var period = settings.ShowsUsage ? settings.UsagePeriod : (UsagePeriod?)null;
        try
        {
            var fetched = await service.FetchAsync(account.Address, account.ApiPath, account.Key, period,
                CancellationToken.None);
            Apply(account.Id, current, state, fetched, null);
        }
        catch (BalanceException e)
        {
            Apply(account.Id, current, state, null, e.Message);
        }
        catch (Exception e)
        {
            Apply(account.Id, current, state, null, "查询失败：" + e.Message);
        }
    }

    private void Apply(Guid accountId, int current, AccountState state, BalanceSnapshot? fetched, string? failure)
    {
        dispatcher.TryEnqueue(() =>
        {
            if (!refreshes.Accepts(accountId, current)) return;
            state.IsLoading = false;
            state.IsStale = false;
            if (fetched is not null)
            {
                state.Snapshot = fetched;
                state.Error = null;
            }
            else
            {
                state.Error = failure;
            }
            Raise(nameof(MenuBarState));
        });
    }

    public void Save(AppSettings next)
    {
        if (preview) return;
        // The settings dialog edits a copy taken when it opened; a drag while it was open already saved a newer
        // position, which must not be overwritten with the older copy.
        next.Bar = settings.Bar;
        store.Save(next);
        settings = next;
        RebuildStates();
        Schedule();
        Raise(nameof(MenuBarAccountId));
        Raise(nameof(MenuBarState));
        AccountsChanged?.Invoke(this, EventArgs.Empty);
        RefreshAll();
    }

    public void SaveBarPosition(double x, double y)
    {
        if (preview) return;
        settings.Bar = new BarPosition { X = x, Y = y };
        try { store.Save(settings); } catch (IOException) { /* best effort */ }
    }

    /// A fresh copy of the settings (keys included) for editing.
    public AppSettings Draft()
    {
        var json = System.Text.Json.JsonSerializer.Serialize(settings);
        return System.Text.Json.JsonSerializer.Deserialize<AppSettings>(json) ?? new AppSettings();
    }

    private void RebuildStates()
    {
        var previous = States.ToDictionary(s => s.Account.Id);
        States = settings.Accounts.Select(account =>
        {
            var state = previous.TryGetValue(account.Id, out var old) ? old : new AccountState(account);
            state.Account = account;
            state.Owner = this;
            return state;
        }).ToList();
        Raise(nameof(States));
        Raise(nameof(MenuBarAccountId));
        Raise(nameof(MenuBarState));
    }

    private static AppSettings PreviewSettings()
    {
        var low = new Account { Name = "示例站点", Address = "https://example.com", Threshold = 5 };
        var healthy = new Account { Name = "备用量", Address = "https://backup.example.com", Threshold = 1 };
        return new AppSettings { Accounts = [low, healthy], MenuBarAccountId = low.Id };
    }

    public void SeedPreview()
    {
        if (!preview || States.Count == 0) return;
        var models = new List<ModelUsage> { new("example-model", 1_234_567, 0.001235m), new("example-large", null, null) };
        States[0].Snapshot = new BalanceSnapshot(3.20m, "USD", BalanceKind.Wallet, false, models, DateTimeOffset.Now);
        if (States.Count > 1)
        {
            States[1].Snapshot = new BalanceSnapshot(48.00m, "USD", BalanceKind.Wallet, false, models,
                DateTimeOffset.Now.AddMinutes(-15));
            States[1].Error = "网络连接失败，请检查网络或请求地址。";
        }
    }

    public void Dispose()
    {
        timer?.Dispose();
        service.Dispose();
    }

    private void Raise([CallerMemberName] string? name = null) =>
        PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(name));
}
