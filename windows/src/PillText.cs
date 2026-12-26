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

    public static PillText From(AccountState? state)
    {
        if (state?.Snapshot is { } snapshot)
        {
            var amount = snapshot.Unlimited ? "不限额" : AmountText.Format(snapshot.Amount);
            var unit = snapshot.Unlimited ? "" : snapshot.Unit;
            var low = !snapshot.Unlimited && snapshot.Amount < state.Account.Threshold;
            var tooltip = state.HasError
                ? $"{state.Account.Name}：{state.Error}"
                : $"{state.Account.Name} · {state.Secondary}";
            return new PillText(amount, unit, low, state.IsLoading, state.HasError, tooltip);
        }
        return new PillText("—", "", false, state?.IsLoading == true, state?.HasError == true,
                            state is null ? "尚未配置连接" : state.Account.Name + " · 尚未刷新");
    }
}
