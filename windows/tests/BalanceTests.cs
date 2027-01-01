using System.Text.Json;
using ApiBalancePet;
using Xunit;

namespace ApiBalancePet.Tests;

public class BalanceParserTests
{
    private static JsonElement Json(string json) => JsonDocument.Parse(json).RootElement;

    [Fact]
    public void WalletBalanceWins()
    {
        var snapshot = BalanceParser.Parse(Json("""{"balance": 12.34, "unit": "USD"}"""));
        Assert.Equal(BalanceKind.Wallet, snapshot.Kind);
        Assert.Equal(12.34m, snapshot.Amount);
        Assert.Equal("USD", snapshot.Unit);
    }

    [Fact]
    public void WalletZeroIsValid() =>
        Assert.Equal(0m, BalanceParser.Parse(Json("""{"balance": 0}""")).Amount);

    [Fact]
    public void QuotaLimitedReadsRemaining()
    {
        Assert.Equal(30m, BalanceParser.Parse(Json("""{"mode": "quota_limited", "remaining": 30}""")).Amount);
        var nested = BalanceParser.Parse(Json("""{"mode": "quota_limited", "quota": {"remaining": 5}}"""));
        Assert.Equal(5m, nested.Amount);
        Assert.Equal(BalanceKind.Quota, nested.Kind);
    }

    [Fact]
    public void SubscriptionMinusOneIsUnlimited()
    {
        var snapshot = BalanceParser.Parse(Json("""{"remaining": -1, "subscription": {"name": "Pro"}}"""));
        Assert.Equal(BalanceKind.Subscription, snapshot.Kind);
        Assert.True(snapshot.Unlimited);
    }

    [Fact]
    public void DataWrapperIsUnwrapped()
    {
        var snapshot = BalanceParser.Parse(Json(
            """{"data": {"balance": 3.5, "model_stats": [{"model": "m", "total_tokens": 10, "actual_cost": 0.1}]}}"""));
        Assert.Single(snapshot.Models);
    }

    [Theory]
    [InlineData("""{}""")]
    [InlineData("""{"balance": "NaN"}""")]
    [InlineData("""{"balance": true}""")]
    [InlineData("""{"balance": null}""")]
    [InlineData("""{"mode": "quota_limited", "rate_limits": []}""")]
    [InlineData("""{"isValid": false, "balance": 10}""")]
    [InlineData("""{"isValid": 0, "balance": 10}""")]
    public void RejectsInvalidPayloads(string json) =>
        Assert.Throws<BalanceException>(() => BalanceParser.Parse(Json(json)));

    [Fact]
    public void ActualCostIgnoresListPrice()
    {
        var snapshot = BalanceParser.Parse(Json("""
            {"balance": 1, "model_stats": [
              {"model": "a", "total_tokens": 1234, "actual_cost": 0.001235, "cost": 100},
              {"model": "b", "total_tokens": 0, "actual_cost": 0},
              {"model": "c", "cost": 9876},
              {"model": "d", "total_tokens": "NaN", "actual_cost": true}
            ]}
            """));
        Assert.Equal(0.001235m, snapshot.Models[0].ActualCost);
        Assert.Equal(1234, snapshot.Models[0].Tokens);
        Assert.Equal(0m, snapshot.Models[1].ActualCost);
        Assert.Null(snapshot.Models[2].ActualCost);
        Assert.Null(snapshot.Models[3].Tokens);
        Assert.Null(snapshot.Models[3].ActualCost);
    }

    [Fact]
    public void LifetimeTotalsAreNotRows()
    {
        var snapshot = BalanceParser.Parse(Json("""{"balance": 1, "usage": {"total": {"actual_cost": 999}}}"""));
        Assert.Empty(snapshot.Models);
    }

    [Fact]
    public void AmountFormatting()
    {
        Assert.Equal("0.0042", AmountText.Format(0.0042m));
        Assert.Equal("1,234.50", AmountText.Format(1234.5m));
        Assert.Equal("0.00", AmountText.Format(0m));
        Assert.Equal("24.84 USD", AmountText.MenuBar(24.84m, "USD"));
        Assert.Equal("1,234", AmountText.Tokens(1234));
        Assert.Equal("未提供", AmountText.Cost(null));
    }
}

public class DeepSeekTests
{
    private static JsonElement Json(string json) => JsonDocument.Parse(json).RootElement;

    [Fact]
    public void BalanceInfosGiveCnyWalletBalanceIncludingGrantedCredit()
    {
        var snapshot = BalanceParser.Parse(Json("""
            {"is_available": true, "balance_infos": [
              {"currency": "CNY", "total_balance": "110.00", "granted_balance": "10.00", "topped_up_balance": "100.00"}
            ]}
            """));
        Assert.Equal(110.00m, snapshot.Amount);
        Assert.Equal("CNY", snapshot.Unit);
        Assert.Equal(BalanceKind.Wallet, snapshot.Kind);
        Assert.False(snapshot.Unlimited);
        Assert.Empty(snapshot.Models);
    }

    [Fact]
    public void UsdEntryIsUsedWhenItIsTheOneReported()
    {
        var snapshot = BalanceParser.Parse(Json("""
            {"is_available": false, "balance_infos": [{"currency": "USD", "total_balance": "0.03", "granted_balance": "0.00", "topped_up_balance": "0.03"}]}
            """));
        Assert.Equal(0.03m, snapshot.Amount);
        Assert.Equal("USD", snapshot.Unit);
    }

    [Fact]
    public void FirstCurrencyEntryWinsAndCurrenciesAreNeverMixed()
    {
        var snapshot = BalanceParser.Parse(Json("""
            {"balance_infos": [{"currency": "CNY", "total_balance": "20.50"}, {"currency": "USD", "total_balance": "3.10"}]}
            """));
        Assert.Equal("CNY", snapshot.Unit);
        Assert.Equal(20.50m, snapshot.Amount);
    }

    [Theory]
    [InlineData("""{"is_available": true, "balance_infos": []}""")]
    [InlineData("""{"is_available": true, "balance_infos": [{"currency": "CNY", "total_balance": "abc"}]}""")]
    [InlineData("""{"is_available": true}""")]
    public void DeepSeekPayloadWithoutUsableBalanceIsRejected(string json) =>
        Assert.Throws<BalanceException>(() => BalanceParser.Parse(Json(json)));

    [Fact]
    public void DeepSeekRequestDropsDateRangeAndKeepsBearer()
    {
        using var service = new BalanceService();
        var uri = service.RequestUri("https://api.deepseek.com", DeepSeek.BalancePath, UsagePeriod.Week);
        Assert.Equal("https://api.deepseek.com/user/balance", uri.AbsoluteUri);
        Assert.Equal("", uri.Query);
        var generic = service.RequestUri("https://example.com", "/v1/usage", UsagePeriod.Week);
        Assert.Contains("days=7", generic.Query);
    }

    [Fact]
    public void OnlyDeepSeekOwnBalancePathIsTreatedAsDeepSeek()
    {
        Assert.True(DeepSeek.IsBalanceRequest("https://api.deepseek.com", "/user/balance"));
        Assert.True(DeepSeek.IsBalanceRequest("https://API.deepseek.com/", "/user/balance/"));
        Assert.False(DeepSeek.IsBalanceRequest("https://api.deepseek.com", "/v1/usage"));
        Assert.False(DeepSeek.IsBalanceRequest("https://example.com", "/user/balance"));
        Assert.False(DeepSeek.IsBalanceRequest("http://api.deepseek.com", "/user/balance"));
    }

    [Fact]
    public void PresetFillsAddressPathAndName()
    {
        var account = AccountPresets.DeepSeek("DeepSeek");
        Assert.Equal("https://api.deepseek.com", account.Address);
        Assert.Equal("/user/balance", account.ApiPath);
        Assert.True(account.IsDeepSeek);
        Assert.Equal(5m, account.Threshold);
        Assert.Equal("", account.ProtectedKey);
        Assert.Equal("https://api.deepseek.com/user/balance",
            Endpoint.Build(account.Address, account.ApiPath).AbsoluteUri);
    }
}

public class EndpointTests
{
    [Fact]
    public void PathReplacesAddressPath() =>
        Assert.Equal("https://example.com/api/balance",
            Endpoint.Build("https://example.com/v1", "/api/balance").AbsoluteUri);

    [Fact]
    public void DefaultsToUsagePath() =>
        Assert.Equal("https://example.com/v1/usage", Endpoint.Build("https://example.com", "").AbsoluteUri);

    [Theory]
    [InlineData("http://example.com")]
    [InlineData("https://user:pw@example.com")]
    [InlineData("https://example.com/?a=1")]
    [InlineData("https://example.com/#x")]
    [InlineData("example.com")]
    public void RejectsUnsafeAddresses(string address) =>
        Assert.Throws<BalanceException>(() => Endpoint.Build(address, "/v1/usage"));

    [Theory]
    [InlineData("/a b")]
    [InlineData("relative")]
    [InlineData("//evil.test/a")]
    [InlineData("/foo?key=x")]
    [InlineData("/foo#x")]
    [InlineData("/a\\b")]
    public void RejectsUnsafePaths(string path) =>
        Assert.Throws<BalanceException>(() => Endpoint.Build("https://example.com", path));
}

public class ServiceTests
{
    [Fact]
    public void RangeIsAddedOnlyWhenRequested()
    {
        using var service = new BalanceService();
        var without = service.RequestUri("https://example.com", "/v1/usage", null);
        Assert.Equal("", without.Query);
        var with = service.RequestUri("https://example.com", "/v1/usage", UsagePeriod.Week);
        Assert.Contains("days=7", with.Query);
        Assert.Contains("start_date=", with.Query);
    }

    [Fact]
    public void WindowEndsToday()
    {
        var now = new DateTime(2026, 9, 30);
        Assert.Equal("2026-09-24", UsagePeriod.Week.Window(now).Start);
        Assert.Equal("2026-09-30", UsagePeriod.Month.Window(now).End);
        Assert.Equal("2026-09-01", UsagePeriod.Month.Window(now).Start);
    }
}

public class RefreshTrackerTests
{
    [Fact]
    public void RefreshingOneAccountDoesNotInvalidateAMoreSlowlyRefreshingOne()
    {
        // Two accounts start refreshing together; the second request is issued after the first.
        var refreshes = new RefreshTracker();
        var first = Guid.NewGuid();
        var second = Guid.NewGuid();
        var firstToken = refreshes.Begin(first);
        var secondToken = refreshes.Begin(second);
        // Adding another account (or pressing refresh again) must not make the first answer stale.
        refreshes.Begin(second);
        refreshes.Begin(Guid.NewGuid());
        Assert.True(refreshes.Accepts(first, firstToken));
        Assert.False(refreshes.Accepts(second, secondToken));
    }

    [Fact]
    public void OnlyTheNewestAnswerOfTheSameAccountWins()
    {
        var refreshes = new RefreshTracker();
        var id = Guid.NewGuid();
        var old = refreshes.Begin(id);
        var fresh = refreshes.Begin(id);
        Assert.False(refreshes.Accepts(id, old));
        Assert.True(refreshes.Accepts(id, fresh));
        Assert.False(refreshes.Accepts(Guid.NewGuid(), 1));
    }

    [Fact]
    public void ManyAccountsAllAcceptedAfterRefreshAll()
    {
        var refreshes = new RefreshTracker();
        var ids = Enumerable.Range(0, 5).Select(_ => Guid.NewGuid()).ToList();
        var tokens = ids.Select(id => refreshes.Begin(id)).ToList();
        for (var i = 0; i < ids.Count; i++) Assert.True(refreshes.Accepts(ids[i], tokens[i]));
    }
}

public class StorageTests
{
    [Fact]
    public void KeysRoundTripThroughDpapiWithoutPlaintext()
    {
        var account = new Account { Name = "t", Address = "https://example.com", Key = "sk-secret" };
        Assert.NotEqual("", account.ProtectedKey);
        Assert.DoesNotContain("sk-secret", account.ProtectedKey);
        Assert.Equal("sk-secret", account.Key);
        Assert.Equal("", new Account { Name = "x", Address = "https://x", ProtectedKey = "!!not base64!!" }.Key);
    }

    [Fact]
    public void SettingsFileNeverContainsKeys()
    {
        var dir = Directory.CreateTempSubdirectory();
        try
        {
            var path = Path.Combine(dir.FullName, "settings.json");
            var store = new SettingsStore(path);
            var settings = new AppSettings
            {
                Accounts = [new Account { Name = "a", Address = "https://example.com", Key = "sk-plain" }],
            };
            settings.MenuBarAccountId = settings.Accounts[0].Id;
            store.Save(settings);
            var json = File.ReadAllText(path);
            Assert.DoesNotContain("sk-plain", json);
            var loaded = store.Load();
            Assert.Equal("sk-plain", loaded.Accounts[0].Key);
        }
        finally { dir.Delete(true); }
    }

    [Fact]
    public void InvalidSettingsFallBackToDefaults()
    {
        var dir = Directory.CreateTempSubdirectory();
        try
        {
            var path = Path.Combine(dir.FullName, "settings.json");
            File.WriteAllText(path,
                """{"IntervalSeconds": 5, "UsagePeriod": 99, "Accounts": [{"Name": "", "Address": ""}]}""");
            var loaded = new SettingsStore(path).Load();
            Assert.Equal(300, loaded.IntervalSeconds);
            Assert.Equal(UsagePeriod.Day, loaded.UsagePeriod);
            Assert.Empty(loaded.Accounts);
            File.WriteAllText(path, "not json");
            Assert.Empty(new SettingsStore(path).Load().Accounts);
        }
        finally { dir.Delete(true); }
    }

    [Fact]
    public void ValidationReportsEveryProblem()
    {
        var accounts = new List<Account>
        {
            new() { Name = "", Address = "http://x", Key = "a b", Threshold = -1 },
            new() { Name = "b", Address = "https://example.com" },
            new() { Name = "B", Address = "https://example.com" },
        };
        var errors = SettingsValidator.Errors(accounts, 10, accounts[1].Id);
        Assert.Contains("刷新间隔需为 60～86400 秒。", errors);
        Assert.Contains("请为每个连接填写名称。", errors);
        Assert.Contains(errors, e => e.Contains("不能含空格"));
        Assert.Contains(errors, e => e.Contains("不能小于 0"));
        Assert.Contains(errors, e => e.Contains("不能重复"));
    }
}
