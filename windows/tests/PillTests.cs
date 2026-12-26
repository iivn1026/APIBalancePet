using ApiBalancePet;
using Xunit;

namespace ApiBalancePet.Tests;

public class PillPlacementTests
{
    // 1280x720 with a 48 px taskbar, and the larger 1624x1058 desktop the old position was saved on.
    private static readonly (int Left, int Top, int Right, int Bottom)[] Small = [(0, 0, 1280, 672)];
    private static readonly (int Left, int Top, int Right, int Bottom)[] Large = [(0, 0, 1624, 1018)];
    private const int H = PillPlacement.Height;

    [Fact]
    public void FreshInstallSitsBottomRightJustAboveTheTaskbar()
    {
        var (x, y) = PillPlacement.Resolve(112, H, null, Small);
        Assert.Equal(1280 - 112 - PillPlacement.Edge, x);
        Assert.Equal(672 - H - PillPlacement.Edge, y);
    }

    [Fact]
    public void PositionSavedOnABiggerScreenComesBackOntoScreen()
    {
        // 1510,985 was a fine spot on the bigger desktop; on this one it is past both edges.
        Assert.Equal((1510, 985), PillPlacement.Resolve(96, H, (1510, 985), Large));
        var (x, y) = PillPlacement.Resolve(96, H, (1510, 985), Small);
        Assert.Equal(1280 - 96, x);
        Assert.Equal(672 - H, y);
    }

    [Fact]
    public void PositionThatStillFitsIsKeptExactly()
    {
        Assert.Equal((900, 500), PillPlacement.Resolve(140, H, (900, 500), Large));
    }

    [Fact]
    public void PartlyOffscreenPositionIsNudgedInNotReset()
    {
        Assert.Equal((1624 - 140, 300), PillPlacement.Resolve(140, H, (1600, 300), Large));
        Assert.Equal((0, 300), PillPlacement.Resolve(140, H, (-80, 300), Large));
    }

    [Fact]
    public void SavedBelowTheTaskbarIsLiftedAboveIt()
    {
        var (x, y) = PillPlacement.Resolve(96, H, (800, 660), Small);
        Assert.Equal(800, x);
        Assert.Equal(672 - H, y);
    }

    [Fact]
    public void SecondMonitorKeepsItsOwnSpot()
    {
        (int, int, int, int)[] both = [(0, 0, 1280, 672), (1280, 0, 3200, 1080)];
        Assert.Equal((2500, 900), PillPlacement.Resolve(96, H, (2500, 900), both));
        // Dropped on the right-hand monitor while it was attached; now only the primary remains.
        Assert.Equal((1280 - 96, 672 - H), PillPlacement.Resolve(96, H, (2500, 900), Small));
        // Dropped on a left-hand monitor that is no longer attached.
        Assert.Equal((0, 985), PillPlacement.Resolve(96, H, (-300, 985), Small));
        Assert.Equal((0, 985), PillPlacement.Resolve(96, H, (-300, 985), both));
    }

    [Fact]
    public void GarbageSavedValuesStillGiveAnOnScreenPill()
    {
        foreach (var bad in new (double X, double Y)[] { (double.NaN, 0), (double.PositiveInfinity, 0), (1e30, -1e30), (-50000, 99999) })
        {
            var (x, y) = PillPlacement.Resolve(120, H, bad, Small);
            Assert.InRange(x, 0, 1280 - 120);
            Assert.InRange(y, 0, 672 - H);
        }
    }

    [Fact]
    public void WidePillOnANarrowScreenStartsAtTheLeftEdge()
    {
        Assert.Equal((0, 400), PillPlacement.Resolve(420, H, (100, 400), [(0, 0, 320, 640)]));
    }
}

public class PillTextTests
{
    [Fact]
    public void UnconfiguredShowsADashWithAnExplanation()
    {
        var text = PillText.From(null);
        Assert.Equal("—", text.Amount);
        Assert.Equal("", text.Unit);
        Assert.False(text.Low || text.Busy || text.Error);
        Assert.NotEqual("", text.Tooltip);
    }
}
