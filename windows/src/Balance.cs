using System.Globalization;
using System.Text.Json;

namespace ApiBalancePet;

public enum BalanceKind { Wallet, Quota, Subscription }

public sealed record ModelUsage(string Model, long? Tokens, decimal? ActualCost);

public sealed record BalanceSnapshot(
    decimal Amount, string Unit, BalanceKind Kind, bool Unlimited, IReadOnlyList<ModelUsage> Models, DateTimeOffset FetchedAt);

public sealed class BalanceException(string message) : Exception(message);

/// <summary>DeepSeek serves its account balance from a fixed path and a fixed response shape.</summary>
public static class DeepSeek
{
    public const string Host = "api.deepseek.com";
    public const string Address = "https://api.deepseek.com";
    public const string BalancePath = "/user/balance";

    /// <summary>True when an address and path point at DeepSeek's balance endpoint (host case-insensitive, path exact after trimming).</summary>
    public static bool IsBalanceRequest(string address, string apiPath)
    {
        if (!Uri.TryCreate(address.Trim(), UriKind.Absolute, out var uri)) return false;
        if (!string.Equals(uri.Scheme, Uri.UriSchemeHttps, StringComparison.OrdinalIgnoreCase)) return false;
        if (!string.Equals(uri.Host, Host, StringComparison.OrdinalIgnoreCase)) return false;
        return string.Equals(NormalizePath(uri.AbsolutePath), BalancePath, StringComparison.Ordinal);
    }

    /// <summary>DeepSeek's balance API is a bare host plus /user/balance; strip any trailing slash in the configured path.</summary>
    public static string NormalizePath(string path)
    {
        var trimmed = path.Trim();
        while (trimmed.Length > 1 && trimmed.EndsWith('/')) trimmed = trimmed[..^1];
        return trimmed.Length == 0 ? BalancePath : trimmed;
    }

    /// <summary>
    /// Reads DeepSeek's get-user-balance payload:
    /// {"is_available": true, "balance_infos": [{"currency":"CNY","total_balance":"110.00","granted_balance":"10.00","topped_up_balance":"100.00"}]}.
    /// total_balance already includes granted credit. When both CNY and USD entries exist the first one is shown; mixing currencies is never done.
    /// </summary>
    public static BalanceSnapshot? TryParse(JsonElement root, DateTimeOffset now)
    {
        if (root.ValueKind != JsonValueKind.Object) return null;
        if (!root.TryGetProperty("balance_infos", out var infos) || infos.ValueKind != JsonValueKind.Array) return null;
        foreach (var info in infos.EnumerateArray())
        {
            if (info.ValueKind != JsonValueKind.Object) continue;
            var total = BalanceParser.Decimal(info, "total_balance");
            if (total is null) continue;
            string? currency = info.TryGetProperty("currency", out var currencyElement) &&
                               currencyElement.ValueKind == JsonValueKind.String &&
                               currencyElement.GetString() is { Length: > 0 } text ? text.Trim().ToUpperInvariant() : "USD";
            return new BalanceSnapshot(total.Value, currency, BalanceKind.Wallet, false, [], now);
        }
        return null;
    }
}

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

        // DeepSeek answers in its own shape: balance_infos, amounts as strings, no unit field.
        if (DeepSeek.TryParse(root, now) is { } deepSeek) return deepSeek;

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
