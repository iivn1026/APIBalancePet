using System.Text.Json;
using System.Text.Json.Serialization;

namespace ApiBalancePet;

public sealed record BudgetLimits(decimal? Daily = null, decimal? Monthly = null)
{
    public bool Enabled => Daily is > 0 || Monthly is > 0;
}

public sealed record BudgetAlert(bool Monthly, int Level, bool Estimated)
{
    public string Message => $"{(Monthly ? "月" : "日")}预算已达 {Level}%{(Estimated ? "（含估算）" : "")}";
}

public sealed class DailySpend
{
    public decimal? Actual { get; set; }
    public decimal? Estimate { get; set; }
    public decimal Unassigned { get; set; }
    public int Increases { get; set; }
    public bool Incomplete { get; set; }
    [JsonIgnore] public decimal? Spend => Actual ?? Estimate;
    [JsonIgnore] public bool Comparable => Actual.HasValue || (Estimate.HasValue && Increases == 0 && !Incomplete);
}

public sealed record Projection(int Samples, decimal? Average, decimal? Days)
{
    public string Remaining => Days switch
    {
        null => "样本不足",
        < 1 => "<1 天",
        _ => $"{Days:0} 天",
    };
}

public sealed class SpendingLedger
{
    public Dictionary<DateOnly, DailySpend> Days { get; set; } = [];
    public DateTimeOffset? LastAt { get; set; }
    public decimal? LastBalance { get; set; }
    public DateOnly? AlertDay { get; set; }
    public DateOnly? AlertMonth { get; set; }
    public int DailyLevel { get; set; }
    public int MonthlyLevel { get; set; }

    private DailySpend Entry(DateOnly day)
    {
        if (!Days.TryGetValue(day, out var entry)) Days[day] = entry = new();
        return entry;
    }

    public void SetActual(DateOnly day, decimal cost)
    {
        if (cost < 0) return;
        var entry = Entry(day);
        entry.Actual = cost;
        entry.Estimate = null;
    }

    public void Observe(BalanceSnapshot snapshot)
    {
        var at = snapshot.FetchedAt;
        if (LastAt > at) return;
        if (snapshot.Unlimited)
        {
            LastAt = null;
            LastBalance = null;
            return;
        }

        var day = DateOnly.FromDateTime(at.Date);
        var entry = Entry(day);
        if (LastAt is { } last && last < at && LastBalance is decimal previous)
        {
            var previousDay = DateOnly.FromDateTime(last.Date);
            var delta = previous - snapshot.Amount;
            if (delta < 0) entry.Increases++;
            if (previousDay != day)
            {
                if (delta > 0)
                {
                    entry.Unassigned += delta;
                    entry.Incomplete = true;
                    if (Days.TryGetValue(previousDay, out var prior)) prior.Incomplete = true;
                }
            }
            else if (!entry.Actual.HasValue)
                entry.Estimate = (entry.Estimate ?? 0) + Math.Max(0, delta);
        }
        if (snapshot.DailyCost is decimal cost && snapshot.WindowStart is { } date && date == snapshot.WindowEnd)
            SetActual(date, cost);
        LastAt = at;
        LastBalance = snapshot.Amount;
    }

    public Projection Project(DateOnly today)
    {
        var complete = Days.Where(x => x.Key < today && x.Key >= today.AddDays(-7) && x.Value.Comparable)
            .Select(x => x.Value.Spend!.Value).ToList();
        if (complete.Count < 3) return new(complete.Count, null, null);
        var sum = complete.Sum();
        var average = sum / complete.Count;
        decimal? days = null;
        if (sum > 0 && LastBalance is decimal balance)
            days = decimal.Floor(Math.Max(0, balance) * complete.Count / sum);
        return new(complete.Count, average, days);
    }

    public (decimal? Amount, bool Estimated, int Count) Total(DateOnly date, bool monthly)
    {
        var first = monthly ? date.AddDays(1 - date.Day) : date;
        var days = Days.Where(d => d.Key >= first && d.Key <= date && d.Value.Spend.HasValue)
            .Select(d => d.Value).ToList();
        if (days.Count == 0) return (null, false, 0);
        return (days.Sum(d => d.Spend), days.Any(d => !d.Actual.HasValue), days.Count);
    }

    public IReadOnlyList<BudgetAlert> Check(DateOnly date, BudgetLimits limits, bool fresh)
    {
        if (!fresh || !limits.Enabled) return [];
        var month = date.AddDays(1 - date.Day);
        if (AlertDay != date) DailyLevel = 0;
        if (AlertMonth != month) MonthlyLevel = 0;
        AlertDay = date;
        AlertMonth = month;
        var alerts = new List<BudgetAlert>();
        foreach (var monthly in new[] { false, true })
        {
            var limit = monthly ? limits.Monthly : limits.Daily;
            if (limit is not > 0) continue;
            var total = Total(date, monthly);
            var level = total.Amount >= limit ? 100 : total.Amount >= limit * 0.8m ? 80 : 0;
            if (level <= (monthly ? MonthlyLevel : DailyLevel)) continue;
            if (monthly) MonthlyLevel = level;
            else DailyLevel = level;
            alerts.Add(new BudgetAlert(monthly, level, total.Estimated));
        }
        // The same threshold on both periods needs only one system notification.
        if (alerts.Count == 2 && alerts[0].Level == alerts[1].Level) return [alerts[1]];
        return alerts;
    }

    public void Prune(DateOnly first)
    {
        foreach (var date in Days.Keys.Where(d => d < first).ToList()) Days.Remove(date);
        if (LastAt is { } at && DateOnly.FromDateTime(at.Date) < first)
        {
            LastAt = null;
            LastBalance = null;
        }
    }
}

/// A source is a per-account revision, changed when its endpoint or key changes.
/// No endpoint, API key, model name or response payload is persisted here.
public sealed class SpendingBook
{
    public Dictionary<string, SpendingLedger> Ledgers { get; set; } = [];

    public SpendingLedger For(Guid source, string unit, BalanceKind kind)
    {
        var key = $"{source:N}/{kind}/{unit.Trim().ToUpperInvariant()}";
        if (!Ledgers.TryGetValue(key, out var ledger)) Ledgers[key] = ledger = new();
        return ledger;
    }

    public SpendingLedger Add(Guid source, BalanceSnapshot snapshot)
    {
        var ledger = For(source, snapshot.Unit, snapshot.Kind);
        ledger.Observe(snapshot);
        return ledger;
    }

    // Recover the last successful amount even if the first refresh after a restart fails.
    public BalanceSnapshot? Latest(Guid source)
    {
        var prefix = $"{source:N}/";
        BalanceSnapshot? latest = null;
        foreach (var (key, ledger) in Ledgers)
        {
            if (!key.StartsWith(prefix, StringComparison.Ordinal) || ledger.LastAt is not { } at
                || ledger.LastBalance is not decimal amount || latest?.FetchedAt >= at) continue;
            var parts = key.Split('/', 3);
            if (parts.Length != 3 || !Enum.TryParse<BalanceKind>(parts[1], out var kind)) continue;
            latest = new BalanceSnapshot(amount, parts[2], kind, false, [], at);
        }
        return latest;
    }

    public void Clear(Guid source)
    {
        var prefix = $"{source:N}/";
        foreach (var id in Ledgers.Keys.Where(k => k.StartsWith(prefix, StringComparison.Ordinal)).ToList())
            Ledgers.Remove(id);
    }

    public void Prune(DateOnly today)
    {
        foreach (var ledger in Ledgers.Values) ledger.Prune(today.AddDays(-89));
        foreach (var key in Ledgers.Where(x => x.Value.Days.Count == 0).Select(x => x.Key).ToList())
            Ledgers.Remove(key);
    }

    public static SpendingBook Load(string path)
    {
        if (!File.Exists(path)) return new();
        var book = JsonSerializer.Deserialize<SpendingBook>(File.ReadAllText(path));
        if (book?.Ledgers == null || book.Ledgers.Values.Any(l => l?.Days == null || l.Days.Values.Any(d => d == null)))
            throw new JsonException("历史记录格式无效");
        return book;
    }

    public void Save(string path)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        var temporary = $"{path}.{Guid.NewGuid():N}.tmp";
        try
        {
            File.WriteAllText(temporary, JsonSerializer.Serialize(this));
            File.Move(temporary, path, overwrite: true);
        }
        finally { File.Delete(temporary); }
    }
}
