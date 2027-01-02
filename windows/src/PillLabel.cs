namespace ApiBalancePet;

/// <summary>
/// What the floating pill shows for one account, computed from plain values so the rules are unit tested
/// without loading WinUI. PillText adds the pixel width and the WinUI-facing From(AccountState?).
/// </summary>
public sealed record PillLabel(string Amount, string Unit, bool Low, bool Busy, bool Error, string Tooltip)
{
    /// <summary>No connection configured yet: a dash with an explanation in the tooltip.</summary>
    public static PillLabel None => new("—", "", false, false, false, "尚未配置连接");

    public static PillLabel For(string name, BalanceSnapshot? snapshot, decimal threshold, bool loading, string? error, string secondary)
    {
        var failed = !string.IsNullOrEmpty(error);
        if (snapshot is not null)
        {
            var amount = snapshot.Unlimited ? "不限额" : FormatAmount(snapshot.Amount);
            var unit = snapshot.Unlimited ? "" : snapshot.Unit;
            var low = !snapshot.Unlimited && snapshot.Amount < threshold;
            var tooltip = failed ? $"{name}：{error}" : $"{name} · {secondary}";
            return new PillLabel(amount, unit, low, loading, failed, tooltip);
        }
        return new PillLabel("—", "", false, loading, failed, failed ? $"{name}：{error}" : name + " · 尚未刷新");
    }

    /// <summary>
    /// The same text the macOS menu bar shows: grouped thousands, two decimals, and small non-zero
    /// balances keep up to four so they never read as zero. Grouping adds about one character per three
    /// digits; PillText.Width budgets for that.
    /// </summary>
    public static string FormatAmount(decimal amount)
    {
        decimal magnitude = Math.Abs(amount);
        var small = amount != 0 && magnitude < 0.01m;
        var rounded = Math.Round(amount, small ? 4 : 2, MidpointRounding.AwayFromZero);
        // At two decimals a non-zero balance like 0.004 would become "0.00"; show four instead.
        var layout = small || (rounded == 0 && amount != 0) ? "#,##0.00##" : "#,##0.00";
        return rounded.ToString(layout, System.Globalization.CultureInfo.InvariantCulture);
    }
}
