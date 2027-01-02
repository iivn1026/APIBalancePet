using System.Net.Http;
using System.Net.Http.Headers;
using System.Text.Json;

namespace ApiBalancePet;

public enum UsagePeriod { Day, Week, Month }

public static class Periods
{
    public static int Days(this UsagePeriod period) => period switch
    {
        UsagePeriod.Day => 1,
        UsagePeriod.Week => 7,
        _ => 30,
    };

    public static string Title(this UsagePeriod period) => period switch
    {
        UsagePeriod.Day => "近 24 小时",
        UsagePeriod.Week => "近 7 天",
        _ => "近 30 天",
    };

    /// Inclusive window ending today in the local calendar ("yyyy-MM-dd").
    public static (string Start, string End) Window(this UsagePeriod period, DateTime? now = null)
    {
        var today = (now ?? DateTime.Now).Date;
        var start = today.AddDays(-(period.Days() - 1));
        return (start.ToString("yyyy-MM-dd", System.Globalization.CultureInfo.InvariantCulture),
                today.ToString("yyyy-MM-dd", System.Globalization.CultureInfo.InvariantCulture));
    }
}

/// GET requests to the configured HTTPS endpoint only: Bearer key, no redirects, 20 s timeout.
public sealed class BalanceService : IDisposable
{
    private readonly HttpClient client;

    public BalanceService()
    {
        var handler = new SocketsHttpHandler
        {
            AllowAutoRedirect = false,
            ConnectTimeout = TimeSpan.FromSeconds(20),
        };
        client = new HttpClient(handler) { Timeout = TimeSpan.FromSeconds(20) };
        client.DefaultRequestHeaders.Accept.Add(new MediaTypeWithQualityHeaderValue("application/json"));
        client.DefaultRequestHeaders.UserAgent.ParseAdd("APIBalancePet/3.1");
    }

    public Uri RequestUri(string address, string apiPath, UsagePeriod? period) =>
        Providers.Resolve(address, apiPath).Request(Endpoint.Build(address, apiPath), period, DateTime.Today);

    public async Task<BalanceSnapshot> FetchAsync(string address, string apiPath, string key, UsagePeriod? period,
        CancellationToken cancellationToken)
    {
        var provider = Providers.Resolve(address, apiPath);
        var requested = DateTime.Today;
        var uri = provider.Request(Endpoint.Build(address, apiPath), period, requested);
        using var request = new HttpRequestMessage(HttpMethod.Get, uri);
        request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", key);
        try
        {
            using var response = await client.SendAsync(request, HttpCompletionOption.ResponseContentRead, cancellationToken);
            var status = (int)response.StatusCode;
            var body = await response.Content.ReadAsByteArrayAsync(cancellationToken);
            return Providers.Parse(provider, status, body, period, DateTimeOffset.Now, requested);
        }
        catch (JsonException)
        {
            throw new BalanceException("站点返回的不是 JSON 余额数据。");
        }
        catch (OperationCanceledException) when (!cancellationToken.IsCancellationRequested)
        {
            throw new BalanceException("网络连接失败，请检查网络或请求地址。");
        }
        catch (HttpRequestException)
        {
            throw new BalanceException("网络连接失败，请检查网络或请求地址。");
        }
    }

    public void Dispose() => client.Dispose();
}

public static class AmountText
{
    /// `1,234.50` with two decimals; small non-zero balances keep up to four so they never read as zero.
    public static string Compact(decimal amount) => Format(amount);

    public static string Format(decimal amount, int minimumDigits = 0)
    {
        var digits = amount != 0 && Math.Abs(amount) < 0.01m ? 4 : 2;
        var rounded = Math.Round(amount, digits, MidpointRounding.AwayFromZero);
        if (rounded == 0 && amount != 0) digits = 4;
        var format = "#,##0" + (digits > 0 ? "." + new string('0', Math.Max(minimumDigits, digits)) : "");
        return rounded.ToString(format, System.Globalization.CultureInfo.InvariantCulture);
    }

    /// Menu bar text: amount followed by the unit as reported, e.g. `24.84 USD`.
    public static string MenuBar(decimal amount, string unit) =>
        string.IsNullOrEmpty(unit) ? Format(amount) : $"{Format(amount)} {unit}";

    public static string Tokens(long? tokens) =>
        tokens is null ? "未提供" : tokens.Value.ToString("N0", System.Globalization.CultureInfo.InvariantCulture);

    public static string Cost(decimal? cost) =>
        cost is null ? "未提供" : cost.Value.ToString("N6", System.Globalization.CultureInfo.InvariantCulture) + " USD";

    public static string Time(DateTimeOffset time)
    {
        var local = time.LocalDateTime;
        return local.Date == DateTime.Now.Date ? local.ToString("HH:mm") : local.ToString("MM-dd HH:mm");
    }
}
