using System.Globalization;
using System.Text.Json;

namespace ApiBalancePet;

public enum BalanceKind { Wallet, Quota, Subscription }

public sealed record ModelUsage(string Model, long? Tokens, decimal? ActualCost);

public sealed record BalanceSnapshot(
    decimal Amount, string Unit, BalanceKind Kind, bool Unlimited, IReadOnlyList<ModelUsage> Models, DateTimeOffset FetchedAt);

public sealed class BalanceException(string message) : Exception(message);

/// Parses the compatible balance response. Numbers are read as decimals, never doubles,
/// and list-price fields (`cost`, `total_cost`) are ignored in favour of `actual_cost`.
public static class BalanceParser
{
    public static BalanceSnapshot Parse(JsonElement payload)
    {
        var root = payload;
        if (root.ValueKind == JsonValueKind.Object && root.TryGetProperty("data", out var data) &&
            data.ValueKind == JsonValueKind.Object)
            root = data;
        if (root.ValueKind != JsonValueKind.Object)
            throw new BalanceException("站点返回的不是 JSON 余额数据。");

        if (root.TryGetProperty("isValid", out var valid) && IsFalse(valid))
            throw new BalanceException("API Key 无效，请检查设置。");

        string? mode = root.TryGetProperty("mode", out var modeElement) && modeElement.ValueKind == JsonValueKind.String
            ? modeElement.GetString() : null;
        string unit = root.TryGetProperty("unit", out var unitElement) && unitElement.ValueKind == JsonValueKind.String &&
                      unitElement.GetString() is { Length: > 0 } text ? text : "USD";
        var models = ParseModels(root);
        var now = DateTimeOffset.Now;

        if (TryDecimal(root, "balance", out var balance))
            return new BalanceSnapshot(balance, unit, BalanceKind.Wallet, false, models, now);

        if (mode == "quota_limited")
        {
            if (TryDecimal(root, "remaining", out var remaining))
                return new BalanceSnapshot(remaining, unit, BalanceKind.Quota, false, models, now);
            if (root.TryGetProperty("quota", out var quota) && quota.ValueKind == JsonValueKind.Object &&
                TryDecimal(quota, "remaining", out var nested))
                return new BalanceSnapshot(nested, unit, BalanceKind.Quota, false, models, now);
        }

        if (TryDecimal(root, "remaining", out var subscriptionRemaining))
            return new BalanceSnapshot(subscriptionRemaining == -1 ? 0 : subscriptionRemaining, unit,
                BalanceKind.Subscription, subscriptionRemaining == -1, models, now);
        if (root.TryGetProperty("subscription", out var subscription) && subscription.ValueKind == JsonValueKind.Object &&
            TryDecimal(subscription, "remaining", out var nestedSubscription))
            return new BalanceSnapshot(nestedSubscription == -1 ? 0 : nestedSubscription, unit,
                BalanceKind.Subscription, nestedSubscription == -1, models, now);

        throw new BalanceException("站点返回的不是 JSON 余额数据。");
    }

    private static bool IsFalse(JsonElement element) => element.ValueKind switch
    {
        JsonValueKind.False => true,
        JsonValueKind.Number => element.TryGetDecimal(out var number) && number == 0,
        _ => false,
    };

    private static IReadOnlyList<ModelUsage> ParseModels(JsonElement root)
    {
        if (!root.TryGetProperty("model_stats", out var stats) || stats.ValueKind != JsonValueKind.Array)
            return [];
        var models = new List<ModelUsage>();
        foreach (var row in stats.EnumerateArray())
        {
            if (row.ValueKind != JsonValueKind.Object) continue;
            string? name = String(row, "model") ?? String(row, "model_name");
            if (string.IsNullOrEmpty(name)) continue;
            models.Add(new ModelUsage(name, Tokens(row, "total_tokens"), Decimal(row, "actual_cost")));
        }
        return models;
    }

    private static string? String(JsonElement row, string name) =>
        row.TryGetProperty(name, out var value) && value.ValueKind == JsonValueKind.String ? value.GetString() : null;

    private static bool TryDecimal(JsonElement row, string name, out decimal value)
    {
        value = 0;
        var parsed = Decimal(row, name);
        if (parsed is null) return false;
        value = parsed.Value;
        return true;
    }

    /// Accepts JSON numbers and numeric strings; rejects booleans, NaN, infinity.
    public static decimal? Decimal(JsonElement row, string name)
    {
        if (!row.TryGetProperty(name, out var value)) return null;
        string? raw = value.ValueKind switch
        {
            JsonValueKind.Number => value.GetRawText(),
            JsonValueKind.String => value.GetString()?.Trim(),
            _ => null,
        };
        if (string.IsNullOrEmpty(raw) ||
            !decimal.TryParse(raw, NumberStyles.Float, CultureInfo.InvariantCulture, out var parsed))
            return null;
        return parsed;
    }

    public static long? Tokens(JsonElement row, string name)
    {
        if (!row.TryGetProperty(name, out var value)) return null;
        string? raw = value.ValueKind switch
        {
            JsonValueKind.Number => value.GetRawText(),
            JsonValueKind.String => value.GetString()?.Trim(),
            _ => null,
        };
        return long.TryParse(raw, NumberStyles.Integer, CultureInfo.InvariantCulture, out var parsed) && parsed >= 0
            ? parsed : null;
    }
}

/// Builds the request URL: the address's own path is replaced by the API path.
public static class Endpoint
{
    public const string InvalidAddress = "请输入 HTTPS 地址，不要包含账号、查询参数或 #。";
    public const string InvalidPath = "接口路径需以 / 开头，且不能包含空格、? 或 #。";

    public static Uri Build(string address, string apiPath)
    {
        if (!Uri.TryCreate(address.Trim(), UriKind.Absolute, out var uri) ||
            uri.Scheme != Uri.UriSchemeHttps || string.IsNullOrEmpty(uri.Host) ||
            !string.IsNullOrEmpty(uri.UserInfo) || !string.IsNullOrEmpty(uri.Query) ||
            !string.IsNullOrEmpty(uri.Fragment))
            throw new BalanceException(InvalidAddress);

        var path = apiPath.Trim();
        if (path.Length == 0) path = "/v1/usage";
        if (!path.StartsWith('/') || path.StartsWith("//") || path.Contains('?') || path.Contains('#') ||
            path.Contains('\\') || path.Any(char.IsWhiteSpace))
            throw new BalanceException(InvalidPath);

        var builder = new UriBuilder(uri) { Path = path, Query = string.Empty, Fragment = string.Empty };
        return builder.Uri;
    }
}
