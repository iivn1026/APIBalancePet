using System.ComponentModel;
using System.Runtime.CompilerServices;
using System.Text.Json;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Media;

namespace ApiBalancePet;

public sealed class AccountState
{
    public AccountState(Account account) => Account = account;
    public Account Account { get; set; }
    public AppModel? Owner { get; set; }
    public RefreshClock Clock { get; } = new();
    public BalanceSnapshot? Snapshot => Clock.Snapshot;
    public string? Error => Clock.Error;
    public bool IsLoading => Clock.Loading;
    public bool IsStale { get; set; }
    public SpendingLedger? Ledger { get; set; }
    public bool Expanded { get; set; }
    public int ChartDays { get; set; } = 7;

    public bool HasError => !string.IsNullOrEmpty(Error);

    public bool Low => Snapshot is { Unlimited: false } s && s.Amount < Account.Threshold;

    /// Large amount line, or a placeholder.
    public string Primary => Snapshot is null ? "—" : Snapshot.Unlimited ? "不限额" : AmountText.MenuBar(Snapshot.Amount, Snapshot.Unit);

    public string Secondary
    {
        get
        {
            if (Snapshot is { } s)
            {
                var kind = s.Kind switch
                {
                    BalanceKind.Wallet => "钱包余额",
                    BalanceKind.Quota => "Key 剩余额度",
                    _ => "订阅剩余额度",
                };
                return $"{kind} · {(IsStale ? "旧结果 · 上次成功 " : "")}{AmountText.Time(Clock.LastSuccess ?? s.FetchedAt)}";
            }
            return IsLoading ? "正在刷新…" : Clock.LastAttempt is { } time
                ? $"上次尝试 {AmountText.Time(time)}" : "尚未刷新";
        }
    }

    public string ErrorText => Error ?? "";

    public Visibility ErrorBadge => HasError ? Visibility.Visible : Visibility.Collapsed;
    public Visibility LoadingBadge => IsLoading ? Visibility.Visible : Visibility.Collapsed;
    public Visibility LowBadge => Low ? Visibility.Visible : Visibility.Collapsed;
    public Visibility MenuBarBadge => Account.Id == Owner?.Settings.MenuBarAccountId ? Visibility.Visible : Visibility.Collapsed;

    public IReadOnlyList<ModelRow> Models =>
        Snapshot?.Models.Select(m => new ModelRow(m)).ToList() ?? [];

    public Brush AmountBrush => Low
        ? new SolidColorBrush(Microsoft.UI.Colors.HotPink)
        : Application.Current.Resources.TryGetValue("TextFillColorPrimaryBrush", out var brush) && brush is Brush primary
            ? primary
            : new SolidColorBrush(Microsoft.UI.Colors.White);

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
    private readonly DispatcherTimer timer = new() { Interval = TimeSpan.FromSeconds(5) };
    private readonly RefreshSchedule schedule = new();
    private readonly Dictionary<Guid, CancellationTokenSource> running = [];
    private readonly string historyPath = Path.Combine(AppSettings.Folder, "spending.json");
    private SpendingBook book = new();
    private bool historyReadable = true;
    private bool disposed;
    internal BudgetNotifications Notifications { get; } = new();
    public string HistoryError { get; private set; } = "";
    private readonly bool preview;
    /// Per-account request numbers: one account's refresh never invalidates another account's answer.
    private readonly RefreshTracker refreshes = new();
    private AppSettings settings;

    public event PropertyChangedEventHandler? PropertyChanged;
    public event EventHandler? AccountsChanged;

    public AppModel(bool preview)
    {
        this.preview = preview;
        settings = preview ? PreviewSettings() : store.Load();
        if (!preview)
        {
            try
            {
                book = SpendingBook.Load(historyPath);
                book.Prune(DateOnly.FromDateTime(DateTime.Today));
                if (File.Exists(historyPath)) SaveHistory();
            }
            catch (Exception e) when (e is IOException or JsonException or UnauthorizedAccessException)
            {
                historyReadable = false;
                HistoryError = "历史记录读取失败，已保留原文件。";
            }
            timer.Tick += OnTimer;
        }
        RebuildStates();
    }

    public IReadOnlyList<AccountState> States { get; private set; } = [];

    /// The account the bar shows; changes whenever the selection in settings changes.
    public Guid? MenuBarAccountId => settings.MenuBarAccountId;
    public AppSettings Settings => settings;
    public bool IsPreview => preview;

    public AccountState? MenuBarState =>
        States.FirstOrDefault(s => s.Account.Enabled && s.Account.Id == settings.MenuBarAccount?.Id)
        ?? States.FirstOrDefault(s => s.Account.Enabled);

    public void Start()
    {
        if (preview) return;
        Schedule();
        RefreshAll();
    }

    private void Schedule()
    {
        timer.Stop();
        schedule.Reset(DateTimeOffset.Now, settings.IntervalSeconds);
        timer.Start();
        Notifications.Configure(States.Any(s => s.Account.Enabled && s.Account.Budgets.Values.Any(b => b.Enabled)));
    }

    private void OnTimer(object? sender, object args)
    {
        var now = DateTimeOffset.Now;
        var changed = false;
        foreach (var state in States)
        {
            var stale = state.Clock.IsStale(now, settings.IntervalSeconds);
            if (state.IsStale == stale) continue;
            state.IsStale = stale;
            changed = true;
        }
        if (changed) Raise(nameof(MenuBarState));
        if (schedule.TakeDue(now)) RefreshAll();
    }

    public void RefreshAll()
    {
        if (preview || disposed) return;
        foreach (var state in States.Where(s => s.Account.Enabled))
            _ = RefreshAsync(state);
    }

    public async Task RefreshAsync(AccountState state)
    {
        var account = state.Account;
        if (preview || disposed || !account.Enabled || !States.Contains(state) || running.ContainsKey(account.Id)) return;
        var current = refreshes.Begin(account.Id);
        using var cancel = new CancellationTokenSource();
        running.Add(account.Id, cancel);
        state.Clock.Begin(DateTimeOffset.Now);
        Raise(nameof(MenuBarState));
        var period = settings.ShowsUsage ? settings.UsagePeriod : (UsagePeriod?)null;
        BalanceSnapshot? result = null;
        string? error = null;
        try
        {
            var key = account.Key;
            if (string.IsNullOrWhiteSpace(key)) throw new BalanceException("请在设置中填写 API Key。");
            result = await service.FetchAsync(account.Address, account.ApiPath, key, period, cancel.Token);
        }
        catch (OperationCanceledException) when (cancel.IsCancellationRequested) { return; }
        catch (BalanceException e) { error = e.Message; }
        catch (Exception) { error = "查询失败，请检查连接后重试。"; }
        finally
        {
            if (refreshes.Accepts(account.Id, current)) running.Remove(account.Id);
        }

        if (disposed || !refreshes.Accepts(account.Id, current)) return;
        state.Clock.Complete(result, error, DateTimeOffset.Now);
        state.IsStale = state.Clock.IsStale(DateTimeOffset.Now, settings.IntervalSeconds);
        if (result != null)
        {
            try { Record(state, result); }
            catch (OverflowException) { HistoryError = "金额超出可统计范围。"; }
        }
        Raise(nameof(MenuBarState));
    }

    private void Record(AccountState state, BalanceSnapshot result)
    {
        var date = DateOnly.FromDateTime(result.FetchedAt.Date);
        var account = state.Account;
        book.Prune(date);
        var ledger = book.Add(account.Source, result);
        state.Ledger = ledger;
        var before = (ledger.AlertDay, ledger.AlertMonth, ledger.DailyLevel, ledger.MonthlyLevel);
        var alerts = ledger.Check(date, account.Budget(result.Unit), !result.Unlimited && !state.IsStale);
        if (!SaveHistory())
        {
            (ledger.AlertDay, ledger.AlertMonth, ledger.DailyLevel, ledger.MonthlyLevel) = before;
            return;
        }
        foreach (var alert in alerts)
            Notifications.Show(account.Name, $"{alert.Message} · {result.Unit}");
    }

    private bool SaveHistory()
    {
        if (!historyReadable || preview) return false;
        try
        {
            book.Save(historyPath);
            HistoryError = "";
            return true;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or JsonException)
        {
            HistoryError = "历史记录保存失败，已保留上次保存的数据。";
            return false;
        }
    }

    public void ClearHistory(AccountState state)
    {
        if (preview || disposed || !States.Contains(state) || !historyReadable) return;
        CancelRefresh(state);
        book.Clear(state.Account.Source);
        state.Ledger = null;
        SaveHistory();
        Raise(nameof(MenuBarState));
    }

    private void CancelRefresh(AccountState state)
    {
        refreshes.Invalidate(state.Account.Id);
        state.Clock.Cancel();
        if (running.Remove(state.Account.Id, out var request)) request.Cancel();
    }

    private void CancelRefreshes()
    {
        foreach (var state in States) CancelRefresh(state);
    }

    public void Save(AppSettings next)
    {
        if (preview) return;
        // The settings dialog edits a copy taken when it opened; a drag while it was open already saved a newer
        // position, which must not be overwritten with the older copy.
        next.Bar = settings.Bar;
        foreach (var account in next.Accounts)
        {
            var prior = settings.Accounts.FirstOrDefault(a => a.Id == account.Id);
            if (prior != null && !prior.SameSource(account)) account.SourceRevision = Guid.NewGuid();
        }
        store.Save(next);
        CancelRefreshes();
        foreach (var old in settings.Accounts.Where(a => !next.Accounts.Any(n => n.Source == a.Source)))
            book.Clear(old.Source);
        SaveHistory();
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
            var state = previous.TryGetValue(account.Id, out var old) && old.Account.Source == account.Source
                ? old : new AccountState(account);
            state.Account = account;
            state.Owner = this;
            if (state.Snapshot == null && book.Latest(account.Source) is { } stored)
            {
                state.Clock.Complete(stored with { Provider = Providers.Resolve(account.Address, account.ApiPath).Id }, null);
                state.Ledger = book.For(account.Source, stored.Unit, stored.Kind);
            }
            state.IsStale = state.Clock.IsStale(DateTimeOffset.Now, settings.IntervalSeconds);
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
        States[0].Clock.Complete(new BalanceSnapshot(3.20m, "USD", BalanceKind.Wallet, false, models, DateTimeOffset.Now), null);
        if (States.Count > 1)
        {
            States[1].Clock.Complete(new BalanceSnapshot(48.00m, "USD", BalanceKind.Wallet, false, models,
                DateTimeOffset.Now.AddMinutes(-15)), null);
            States[1].Clock.Complete(null, "网络连接失败，请检查网络或请求地址。");
            States[1].IsStale = true;
        }
    }

    public void Dispose()
    {
        disposed = true;
        timer.Stop();
        timer.Tick -= OnTimer;
        CancelRefreshes();
        Notifications.Dispose();
        service.Dispose();
    }

    private void Raise([CallerMemberName] string? name = null) =>
        PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(name));
}
