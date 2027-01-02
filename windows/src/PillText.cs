namespace ApiBalancePet;

/// <summary>What the pill in the taskbar area shows: the label rules from PillLabel plus its pixel width.</summary>
public sealed record PillText(string Amount, string Unit, bool Low, bool Busy, bool Error, string Tooltip)
{
    /// <summary>Width in pixels: icon, text in Segoe UI Semibold, padding.</summary>
    public int Width
    {
        get
        {
            var text = Unit.Length == 0 ? Amount : $"{Amount} {Unit}";
            // Segoe UI Semibold 13 px: digits are about 8 px, commas and periods about 4.5, space 4, letters 8.6.
            double pixels = 0;
            foreach (var c in text) pixels += c switch
            {
                ',' or '.' => 4.6,
                ' ' => 4.0,
                '¥' or '€' or '$' => 8.4,
                >= '0' and <= '9' => 8.4,
                _ => 8.8,
            };
            var width = 22 + 14 + (int)Math.Ceiling(pixels) + (Busy ? 14 : 0) + 2 * 12;
            return Math.Clamp(width, 96, 420);
        }
    }

    public static PillText From(AccountState? state)
    {
        var label = state is null
            ? PillLabel.None
            : PillLabel.For(state.Account.Name, state.Snapshot, state.Account.Threshold, state.IsLoading, state.HasError ? state.ErrorText + " · " + state.Secondary : null, state.Secondary);
        return new PillText(label.Amount, label.Unit, label.Low, label.Busy, label.Error, label.Tooltip);
    }
}
