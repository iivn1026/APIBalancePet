using System.Globalization;
using System.Text.Json;

namespace ApiBalancePet;

public interface IBalanceProvider
{
    string Id { get; }
    bool SupportsUsage { get; }
    Uri Request(Uri endpoint, UsagePeriod? period, DateTime today) => endpoint;
    BalanceSnapshot Read(JsonElement body, DateTimeOffset now, UsagePeriod? period, DateTime requested);
}

public static class Providers
{
    private static readonly GenericProvider Generic = new();
    private static readonly DeepSeekProvider DeepSeekApi = new();
    private static readonly OpenRouterProvider OpenRouter = new();

    public static IBalanceProvider Resolve(string address, string path)
    {
        if (DeepSeek.IsBalanceRequest(address, path)) return DeepSeekApi;
        if (Uri.TryCreate(address.Trim(), UriKind.Absolute, out var uri)
            && uri.Scheme == Uri.UriSchemeHttps && uri.Host == "openrouter.ai"
            && path.Trim().TrimEnd('/') == OpenRouterProvider.Path) return OpenRouter;
        return Generic;
    }

    private static void CheckStatus(IBalanceProvider provider, int status)
    {
        if (status is >= 200 and < 300) return;
        throw new BalanceException(status switch
        {
            401 => "API Key 无效，请检查设置。",
            403 when provider == OpenRouter => "权限不足。组织账户请使用管理密钥或组织管理员创建的密钥。",
            403 => "此 Key 没有查询权限。",
            404 => "没有找到余额接口，请检查地址。",
            429 => "查询太频繁，请稍后再试。",
            _ => $"查询失败（HTTP {status}），请稍后再试。",
        });
    }

    public static BalanceSnapshot Parse(IBalanceProvider provider, int status, ReadOnlyMemory<byte> body,
        UsagePeriod? period, DateTimeOffset now, DateTime? requested = null)
    {
        CheckStatus(provider, status);
        using var document = JsonDocument.Parse(body);
        var root = document.RootElement;
        if (root.ValueKind != JsonValueKind.Object) throw Invalid();
        return provider.Read(root, now, period, requested ?? now.Date) with { Provider = provider.Id };
    }

    internal static BalanceException Invalid() => new("站点返回的不是有效余额数据。");
}

internal sealed class GenericProvider : IBalanceProvider
{
    public string Id => "generic";
    public bool SupportsUsage => true;

    public Uri Request(Uri endpoint, UsagePeriod? period, DateTime today)
    {
        if (period is null) return endpoint;
        var (start, end) = period.Value.Window(today);
        return new UriBuilder(endpoint) { Query = $"start_date={start}&end_date={end}&days={period.Value.Days()}" }.Uri;
    }

    public BalanceSnapshot Read(JsonElement body, DateTimeOffset now, UsagePeriod? period, DateTime requested)
    {
        var snapshot = BalanceParser.Parse(body) with { FetchedAt = now };
        if (period is null) return snapshot with { Models = [] };
        var end = DateOnly.FromDateTime(requested);
        var start = end.AddDays(1 - period.Value.Days());
        // A requested range alone does not prove that the server honored it. Only a
        // dated, single-day actual_cost in the balance unit can replace an estimate.
        if (body.TryGetProperty("data", out var data) && data.ValueKind == JsonValueKind.Object) body = data;
        decimal? daily = null;
        var date = end.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);
        if (start == end && body.TryGetProperty("usage", out var usage) && usage.ValueKind == JsonValueKind.Object
            && usage.TryGetProperty("start", out var from) && from.ToString() == date
            && usage.TryGetProperty("end", out var to) && to.ToString() == date
            && usage.TryGetProperty("total", out var total) && total.ValueKind == JsonValueKind.Object
            && BalanceParser.Decimal(total, "actual_cost") is decimal cost && cost >= 0
            && (total.TryGetProperty("unit", out var unit) ? unit.ToString() : "USD")
                .Equals(snapshot.Unit, StringComparison.OrdinalIgnoreCase))
            daily = cost;
        return snapshot with { WindowStart = start, WindowEnd = end, DailyCost = daily };
    }
}

internal sealed class DeepSeekProvider : IBalanceProvider
{
    public string Id => "deepseek";
    public bool SupportsUsage => false;

    public BalanceSnapshot Read(JsonElement body, DateTimeOffset now, UsagePeriod? period, DateTime requested) =>
        DeepSeek.TryParse(body, now) ?? throw Providers.Invalid();
}

internal sealed class OpenRouterProvider : IBalanceProvider
{
    public const string Path = "/api/v1/credits";
    public string Id => "openrouter";
    public bool SupportsUsage => false;

    public BalanceSnapshot Read(JsonElement body, DateTimeOffset now, UsagePeriod? period, DateTime requested)
    {
        if (!body.TryGetProperty("data", out var data) || data.ValueKind != JsonValueKind.Object
            || BalanceParser.Decimal(data, "total_credits") is not decimal credits
            || BalanceParser.Decimal(data, "total_usage") is not decimal used)
            throw Providers.Invalid();
        var remaining = credits - used;
        if (BalanceParser.Decimal(data, "grant_credits") is decimal grant
            && BalanceParser.Decimal(data, "grant_usage") is decimal usedGrant)
            remaining += Math.Max(0, grant - usedGrant);
        return new BalanceSnapshot(remaining, "USD", BalanceKind.Wallet, false, [], now);
    }
}
