using System.Net;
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

    public Uri RequestUri(string address, string apiPath, UsagePeriod? period)
    {
        var uri = Endpoint.Build(address, apiPath);
        // DeepSeek's /user/balance takes no date range; the date parameters belong to the stats-style API only.
        if (period is null || DeepSeek.IsBalanceRequest(address, apiPath)) return uri;
        var (start, end) = period.Value.Window();
        var separator = string.IsNullOrEmpty(uri.Query) ? "?" : "&";
        return new Uri(uri.AbsoluteUri + separator +
                       $"start_date={start}&end_date={end}&days={period.Value.Days()}");
    }

    public async Task<BalanceSnapshot> FetchAsync(string address, string apiPath, string key, UsagePeriod? period,
        CancellationToken cancellationToken)
    {
        var uri = RequestUri(address, apiPath, period);
        using var request = new HttpRequestMessage(HttpMethod.Get, uri);
        request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", key);
        HttpResponseMessage response;
        byte[] body;
        try
        {
            response = await client.SendAsync(request, HttpCompletionOption.ResponseContentRead, cancellationToken);
            body = await response.Content.ReadAsByteArrayAsync(cancellationToken);
        }
        catch (OperationCanceledException) when (!cancellationToken.IsCancellationRequested)
        {
            throw new BalanceException("网络连接失败，请检查网络或请求地址。");
        }
        catch (HttpRequestException)
        {
            throw new BalanceException("网络连接失败，请检查网络或请求地址。");
        }

        using (response)
        {
            var status = (int)response.StatusCode;
            if (status is < 200 or >= 300)
                throw new BalanceException(status switch
                {
                    401 => "API Key 无效，请检查设置。",
                    403 => "此 Key 没有查询权限。",
                    404 => "没有找到余额接口，请检查地址。",
                    429 => "查询太频繁，请稍后再试。",
                    _ => $"查询失败（HTTP {status}），请稍后再试。",
                });
            try
            {
                using var document = JsonDocument.Parse(body);
                return BalanceParser.Parse(document.RootElement);
            }
            catch (JsonException)
            {
                throw new BalanceException("站点返回的不是 JSON 余额数据。");
            }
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
