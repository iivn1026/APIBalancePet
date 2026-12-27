namespace ApiBalancePet;

/// <summary>What the pill in the taskbar area shows. Kept free of Win32 so it can be unit tested.</summary>
public sealed record PillText(string Amount, string Unit, bool Low, bool Busy, bool Error, string Tooltip)
{
    /// <summary>Width in pixels: icon, text in Segoe UI Semibold, padding.</summary>
    public int Width
    {
        get
        {
            var text = Unit.Length == 0 ? Amount : $"{Amount} {Unit}";
            var width = 22 + 14 + (int)Math.Ceiling(text.Length * 8.4) + (Busy ? 14 : 0) + 2 * 12;
            return Math.Clamp(width, 96, 420);
        }
    }

    public static PillText From(AccountState? state) =>
        state is null
            ? new PillText("—", "", false, false, false, "尚未配置连接")
            : Compose(state.Account.Name, state.Snapshot, state.Account.Threshold, state.IsLoading, state.Error, state.Secondary);

    /// <summary>Everything the pill needs from an account, as plain values so it can be unit tested.</summary>
    public static PillText Compose(string name, BalanceSnapshot? snapshot, decimal threshold, bool loading, string? error, string secondary)
    {
        var failed = !string.IsNullOrEmpty(error);
        if (snapshot is not null)
        {
            var amount = snapshot.Unlimited ? "不限额" : AmountText.Format(snapshot.Amount);
            var unit = snapshot.Unlimited ? "" : snapshot.Unit;
            var low = !snapshot.Unlimited && snapshot.Amount < threshold;
            var tooltip = failed ? $"{name}：{error}" : $"{name} · {secondary}";
            return new PillText(amount, unit, low, loading, failed, tooltip);
        }
        return new PillText("—", "", false, loading, failed, name + " · 尚未刷新");
    }
}
