namespace ApiBalancePet;

/// <summary>
/// Where the floating pill sits. Pure arithmetic, unit tested: a saved position comes from an
/// earlier run and may belong to a different screen layout (a wider monitor, another scaling),
/// so it is only a preference and the pill is always pulled back into a work area.
/// </summary>
public static class PillPlacement
{
    public const int Height = 34;
    public const int Edge = 12;

    private readonly record struct Area(int Left, int Top, int Right, int Bottom);

    /// <summary>
    /// Top-left corner for a pill of the given size on the given work areas (the first one is the
    /// primary screen). Without a saved position it sits bottom right, the same distance from the
    /// right edge as from the bottom. A saved position keeps its place when it is still inside a
    /// work area, and is otherwise moved to the nearest spot fully inside the nearest work area.
    /// </summary>
    public static (int X, int Y) Resolve(int width, int height, (double X, double Y)? saved, IReadOnlyList<(int Left, int Top, int Right, int Bottom)> workAreas)
    {
        if (workAreas.Count == 0) return ((int)Math.Round(saved?.X ?? 0), (int)Math.Round(saved?.Y ?? 0));
        var primary = Cast(workAreas[0]);
        if (saved is not { } position || double.IsNaN(position.X) || double.IsNaN(position.Y)
            || double.IsInfinity(position.X) || double.IsInfinity(position.Y))
        {
            return (Math.Max(primary.Left, primary.Right - width - Edge), Math.Max(primary.Top, primary.Bottom - height - Edge));
        }
        var wanted = new Area((int)Math.Clamp(Math.Round(position.X), int.MinValue / 2, int.MaxValue / 2),
                              (int)Math.Clamp(Math.Round(position.Y), int.MinValue / 2, int.MaxValue / 2),
                              0, 0);
        wanted = new Area(wanted.Left, wanted.Top, wanted.Left + width, wanted.Top + height);
        var target = primary;
        long best = long.MaxValue;
        foreach (var raw in workAreas)
        {
            var area = Cast(raw);
            long gapX = Gap(area.Left, area.Right, wanted.Left, wanted.Right);
            long gapY = Gap(area.Top, area.Bottom, wanted.Top, wanted.Bottom);
            var distance = gapX * gapX + gapY * gapY;
            if (distance < best)
            {
                best = distance;
                target = area;
            }
        }
        return (Inside(wanted.Left, width, target.Left, target.Right), Inside(wanted.Top, height, target.Top, target.Bottom));
    }

    private static Area Cast((int Left, int Top, int Right, int Bottom) area) => new(area.Left, area.Top, area.Right, area.Bottom);

    private static long Gap(int areaStart, int areaEnd, int itemStart, int itemEnd) =>
        Math.Max(0, Math.Max(areaStart - itemEnd, itemStart - areaEnd));

    /// Keeps [value, value + size] inside [start, end], preferring the start when it does not fit.
    private static int Inside(int value, int size, int start, int end) => end - start <= size ? start : Math.Clamp(value, start, end - size);
}
