using System.Globalization;
using System.Text.Json;
using Xunit;

namespace ApiBalancePet.Tests;

public class InsightsTests
{
    private static BalanceSnapshot Snapshot(DateTimeOffset at, decimal balance, string unit = "USD",
        BalanceKind kind = BalanceKind.Wallet) => new(balance, unit, kind, false, [], at);

    [Fact]
    public void RefreshFailureKeepsTimestampUntilRecovery()
    {
        var clock = new RefreshClock();
        var now = DateTimeOffset.Now;
        clock.Begin(now);
        clock.Complete(null, "offline");
        Assert.Null(clock.Snapshot);
        Assert.False(clock.IsStale(now, 60));
        clock.Complete(Snapshot(now, 0), null);
        Assert.False(clock.IsStale(now, 60));
        Assert.True(clock.IsStale(now.AddMinutes(1), 60));
        clock.Begin(now.AddSeconds(5));
        clock.Complete(null, "offline");
        clock.Complete(null, "offline");
        Assert.True(clock.IsStale(now.AddSeconds(6), 60));
        Assert.Equal(now, clock.LastSuccess);
        Assert.Equal(0m, clock.Snapshot!.Amount);
        clock.Complete(Snapshot(now.AddSeconds(8), 12), null, now.AddSeconds(9));
        Assert.Equal(now.AddSeconds(9), clock.LastSuccess);
        Assert.Equal(now.AddSeconds(8), clock.Snapshot!.FetchedAt);
        Assert.Null(clock.Error);
        Assert.False(clock.IsStale(now.AddSeconds(9), 60));
    }

    [Fact]
    public void SleepReschedulesOnceAndRemovalInvalidatesRequests()
    {
        var schedule = new RefreshSchedule();
        var now = DateTimeOffset.Now;
        schedule.Reset(now, 60);
        schedule.Reset(now, 300);
        Assert.False(schedule.TakeDue(now.AddMinutes(1)));
        Assert.True(schedule.TakeDue(now.AddHours(8)));
        Assert.False(schedule.TakeDue(now.AddHours(8)));
        var tracker = new RefreshTracker();
        var id = Guid.NewGuid();
        var old = tracker.Begin(id);
        tracker.Invalidate(id);
        Assert.False(tracker.Accepts(id, old));
    }

    [Fact]
    public void SharedProviderCases()
    {
        using var service = new BalanceService();
        foreach (var item in Fixtures.Json("providers.json").GetProperty("cases").EnumerateArray())
        {
            var address = item.GetProperty("address").GetString()!;
            var path = item.GetProperty("apiPath").GetString()!;
            var provider = Providers.Resolve(address, path);
            var range = Enum.TryParse<UsagePeriod>(item.GetProperty("period").GetString(), true, out var p)
                ? p : (UsagePeriod?)null;
            Assert.Equal(item.GetProperty("provider").GetString(), provider.Id);
            Assert.Equal(provider.SupportsUsage && range.HasValue, service.RequestUri(address, path, range).Query.Length > 0);
            var expected = item.GetProperty("expect");
            BalanceSnapshot Read() => Providers.Parse(provider, item.GetProperty("httpStatus").GetInt32(),
                JsonSerializer.SerializeToUtf8Bytes(item.GetProperty("body")), range, DateTimeOffset.Now);
            if (expected.TryGetProperty("error", out var error))
            {
                var failure = Assert.Throws<BalanceException>(() => Read());
                Assert.Contains(error.GetString() switch
                {
                    "noPermission" => "权限",
                    "keyRejected" => "无效",
                    _ => "余额数据"
                }, failure.Message);
                continue;
            }
            var snapshot = Read();
            Assert.Equal(expected.GetProperty("unit").GetString(), snapshot.Unit);
            Assert.Equal(expected.GetProperty("kind").GetString(), snapshot.Kind.ToString().ToLowerInvariant());
            Assert.Equal(expected.GetProperty("unlimited").GetBoolean(), snapshot.Unlimited);
            if (!snapshot.Unlimited) Assert.Equal(BalanceParser.Decimal(expected, "amount"), snapshot.Amount);
            Assert.Equal(expected.GetProperty("showsModelUsage").GetBoolean(), provider.SupportsUsage);
            var models = expected.GetProperty("models").EnumerateArray().ToArray();
            Assert.Equal(models.Length, snapshot.Models.Count);
            for (var i = 0; i < models.Length; i++)
            {
                Assert.Equal(models[i].GetProperty("model").GetString(), snapshot.Models[i].Model);
                Assert.Equal(BalanceParser.Decimal(models[i], "cost"), snapshot.Models[i].ActualCost);
            }
        }
    }

    [Fact]
    public void SharedCostsAndCurrencyIsolation()
    {
        foreach (var item in Fixtures.Json("cost-analysis.json").GetProperty("cases").EnumerateArray())
        {
            var book = new SpendingBook();
            var source = Guid.NewGuid();
            var unit = item.GetProperty("currency").GetString()!;
            var kind = Enum.Parse<BalanceKind>(item.GetProperty("kind").GetString()!, true);
            foreach (var sample in item.GetProperty("observations").EnumerateArray())
            {
                var at = sample.GetProperty("at").GetDateTimeOffset();
                var observation = Snapshot(at, BalanceParser.Decimal(sample, "amount")!.Value,
                    sample.TryGetProperty("currency", out var currency) ? currency.GetString()! : unit,
                    sample.TryGetProperty("kind", out var type) ? Enum.Parse<BalanceKind>(type.GetString()!, true) : kind)
                    with { Unlimited = sample.TryGetProperty("unlimited", out var u) && u.GetBoolean() };
                book.Add(source, observation);
            }
            var ledger = book.For(source, unit, kind);
            foreach (var settlement in item.GetProperty("settlements").EnumerateArray())
            {
                var day = DateOnly.Parse(settlement.GetProperty("day").GetString()!, CultureInfo.InvariantCulture);
                ledger.SetActual(day, BalanceParser.Decimal(settlement, "actualCost")!.Value);
            }
            var expect = item.GetProperty("expect");
            foreach (var key in new[] { "actualDays", "estimatedDays", "notAttributedDays" })
            {
                if (!expect.TryGetProperty(key, out var dates)) continue;
                foreach (var pair in dates.EnumerateObject())
                {
                    var day = ledger.Days[DateOnly.Parse(pair.Name, CultureInfo.InvariantCulture)];
                    var amount = key switch
                    {
                        "actualDays" => day.Actual,
                        "estimatedDays" => day.Estimate,
                        _ => day.Unassigned
                    };
                    Assert.Equal(BalanceParser.Decimal(dates, pair.Name), amount);
                }
            }
            if (expect.TryGetProperty("dayTotalsByCurrency", out var currencies))
                foreach (var currency in currencies.EnumerateObject())
                    foreach (var pair in currency.Value.EnumerateObject())
                        Assert.Equal(BalanceParser.Decimal(currency.Value, pair.Name),
                            book.For(source, currency.Name, kind).Days[DateOnly.Parse(pair.Name, CultureInfo.InvariantCulture)].Spend);
            if (expect.TryGetProperty("dayTotalsByKind", out var kinds))
                foreach (var type in kinds.EnumerateObject())
                    foreach (var pair in type.Value.EnumerateObject())
                        Assert.Equal(BalanceParser.Decimal(type.Value, pair.Name),
                            book.For(source, unit, Enum.Parse<BalanceKind>(type.Name, true))
                                .Days[DateOnly.Parse(pair.Name, CultureInfo.InvariantCulture)].Spend);
            if (expect.TryGetProperty("increaseEvents", out var increases))
                Assert.Equal(increases.GetInt32(), ledger.Days.Values.Sum(d => d.Increases));
            if (expect.TryGetProperty("ignoredObservations", out _)) Assert.Empty(ledger.Days);
        }
    }

    [Fact]
    public void SharedBudgetCasesSurviveRestarts()
    {
        var root = Fixtures.Json("budget.json");
        foreach (var item in root.GetProperty("cases").EnumerateArray())
        {
            var ledger = new SpendingLedger();
            var limit = BalanceParser.Decimal(root, "budget")!.Value;
            foreach (var step in item.GetProperty("steps").EnumerateArray())
            {
                var date = DateOnly.FromDateTime(step.GetProperty("localNoon").GetDateTimeOffset().Date);
                ledger.SetActual(date, BalanceParser.Decimal(step, "spend")!.Value);
                var fresh = !step.TryGetProperty("stale", out _) && !step.TryGetProperty("failed", out _);
                var enabled = !step.TryGetProperty("budgetEnabled", out var on) || on.GetBoolean();
                var alerts = ledger.Check(date, new BudgetLimits(enabled ? limit : null, null), fresh);
                Assert.Equal(step.GetProperty("expectAlerts").EnumerateArray().Select(v => v.GetString()).ToArray(),
                    alerts.Select(a => a.Level == 100 ? "exceeded" : "warning").ToArray());
                ledger = JsonSerializer.Deserialize<SpendingLedger>(JsonSerializer.Serialize(ledger))!;
            }
        }
    }

    [Fact]
    public void RollingTotalsAreNeverChargedAgain()
    {
        var provider = Providers.Resolve("https://example.com", "/v1/usage");
        var at = DateTimeOffset.Parse("2027-03-01T10:00:00+08:00");
        using var doc = JsonDocument.Parse("""
            {"balance":100,"unit":"USD","usage":{"start":"2027-03-01","end":"2027-03-01","total":{"actual_cost":12}}}
            """);
        var daily = Providers.Parse(provider, 200, JsonSerializer.SerializeToUtf8Bytes(doc.RootElement), UsagePeriod.Day, at);
        var rolling = Providers.Parse(provider, 200, JsonSerializer.SerializeToUtf8Bytes(doc.RootElement), UsagePeriod.Week, at);
        Assert.Null(rolling.DailyCost);
        Assert.Equal(12m, daily.DailyCost);
        var ledger = new SpendingLedger();
        ledger.Observe(daily);
        ledger.Observe(daily with { FetchedAt = at.AddMinutes(1), Amount = 85 });
        ledger.Observe(rolling with { FetchedAt = at.AddMinutes(2), Amount = 82 });
        var day = DateOnly.FromDateTime(at.Date);
        Assert.Equal(12m, ledger.Total(day, true).Amount);
        Assert.Null(ledger.Days[day].Estimate);
        ledger.Observe(daily with { FetchedAt = at.AddMinutes(3), DailyCost = 13 });
        Assert.Equal(13m, ledger.Total(day, true).Amount);
    }

    [Fact]
    public void ProjectionNeedsThreeFinishedDaysAndAvoidsRoundingUpOrDown()
    {
        var at = DateTimeOffset.Parse("2027-03-08T10:00:00+08:00");
        var today = DateOnly.FromDateTime(at.Date);
        var ledger = new SpendingLedger();
        ledger.Observe(Snapshot(at, 25));
        ledger.SetActual(today, 900);
        ledger.SetActual(today.AddDays(-1), 25);
        ledger.SetActual(today.AddDays(-2), 0);
        Assert.Null(ledger.Project(today).Days);
        for (var i = 3; i <= 7; i++) ledger.SetActual(today.AddDays(-i), 0);
        Assert.Equal(7m, ledger.Project(today).Days);
        ledger.Observe(Snapshot(at.AddMinutes(1), 24.99m));
        Assert.Equal(6m, ledger.Project(today).Days);
        ledger.Observe(Snapshot(at.AddMinutes(2), 2));
        Assert.Equal("<1 天", ledger.Project(today).Remaining);
        ledger.Observe(Snapshot(at.AddMinutes(3), 0) with { Unlimited = true });
        Assert.Null(ledger.Project(today).Days);
    }

    [Fact]
    public void MonthlyAlertsAndHistoryPersistWithoutLeakingAcrossSources()
    {
        var dir = Directory.CreateTempSubdirectory();
        try
        {
            var path = Path.Combine(dir.FullName, "history.json");
            var book = new SpendingBook();
            var source = Guid.NewGuid();
            var ledger = book.For(source, "USD", BalanceKind.Wallet);
            var march = new DateOnly(2027, 3, 30);
            var budget = new BudgetLimits(null, 100);
            ledger.SetActual(march, 40);
            ledger.SetActual(march.AddDays(1), 43);
            Assert.Equal(80, Assert.Single(ledger.Check(march.AddDays(1), budget, true)).Level);
            book.Save(path);
            book = SpendingBook.Load(path);
            ledger = book.For(source, "usd", BalanceKind.Wallet);
            Assert.Empty(ledger.Check(march.AddDays(1), budget, true));
            var april = march.AddDays(2);
            ledger.SetActual(april, 105);
            Assert.Equal(105m, ledger.Total(april, true).Amount);
            Assert.Equal(100, Assert.Single(ledger.Check(april, budget, true)).Level);
            Assert.Empty(book.For(source, "CNY", BalanceKind.Wallet).Days);
            Assert.Empty(book.For(Guid.NewGuid(), "USD", BalanceKind.Wallet).Days);
            book.Prune(march.AddDays(90));
            Assert.False(ledger.Days.ContainsKey(march));
            Assert.True(ledger.Days.ContainsKey(march.AddDays(1)));
            book.Clear(source);
            Assert.Empty(book.For(source, "USD", BalanceKind.Wallet).Days);
        }
        finally { dir.Delete(true); }
    }

    [Fact]
    public void OfflineRestartRestoresOnlyTheCorrectSourceAndClearDropsIt()
    {
        var source = Guid.NewGuid();
        var now = DateTimeOffset.Now;
        var book = new SpendingBook();
        book.Add(source, Snapshot(now.AddMinutes(-15), 12));
        book.Add(source, Snapshot(now, 0, "CNY"));
        book.Add(Guid.NewGuid(), Snapshot(now.AddSeconds(15), 81));
        book = JsonSerializer.Deserialize<SpendingBook>(JsonSerializer.Serialize(book))!;
        var snapshot = Assert.IsType<BalanceSnapshot>(book.Latest(source));
        Assert.Equal("CNY", snapshot.Unit);
        Assert.Equal(0, snapshot.Amount);
        var clock = new RefreshClock();
        clock.Complete(snapshot, null);
        clock.Begin(now.AddSeconds(1));
        clock.Complete(null, "offline");
        Assert.True(clock.IsStale(now.AddSeconds(2), 60));
        Assert.Equal(now, clock.LastSuccess);
        book.Clear(source);
        Assert.Null(book.Latest(source));
    }

    [Fact]
    public void OldSettingsKeepUnknownFieldsAndRenameKeepsSource()
    {
        var dir = Directory.CreateTempSubdirectory();
        try
        {
            var path = Path.Combine(dir.FullName, "settings.json");
            File.WriteAllText(path, """
                {"Version":4,"Future":1,"Accounts":[{"Name":"a","Address":"https://x","ExtraData":42}]}
                """);
            var store = new SettingsStore(path);
            var settings = store.Load();
            var account = Assert.Single(settings.Accounts);
            var edit = account.Clone();
            edit.Name = "b";
            edit.Budgets["CNY"] = new(10, 100);
            Assert.True(account.SameSource(edit));
            Assert.Empty(account.Budgets);
            edit.ApiPath = "/different";
            Assert.False(account.SameSource(edit));
            settings.Accounts[0] = edit;
            store.Save(settings);
            var loaded = store.Load();
            Assert.Equal(10m, loaded.Accounts[0].Budget("cny").Daily);
            Assert.Equal(1, loaded.Extra!["Future"].GetInt32());
            Assert.Equal(42, loaded.Accounts[0].Extra!["ExtraData"].GetInt32());
        }
        finally { dir.Delete(true); }
    }
}
