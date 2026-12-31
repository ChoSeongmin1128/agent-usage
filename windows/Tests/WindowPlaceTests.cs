using Windows.Graphics;

namespace AgentUsage.Tests;

[TestClass]
public sealed class WindowPlaceTests
{
    private const int Thickness = 72, Gap = 12;
    private static readonly RectInt32 Screen = new(0, 0, 1600, 2560);
    private static readonly RectInt32 AtBottom = new(0, 2488, 1600, Thickness);
    private static readonly RectInt32 HiddenAtBottom = AtBottom with { Y = 2558 };
    private static readonly SizeInt32 Popover = new(465, 180);

    private static RectInt32 Above(RectInt32? pressed, RectInt32 work, RectInt32 taskbar)
    {
        var place = WindowPlace.Above(pressed, Popover, WindowPlace.Free(work, Screen, taskbar), Gap);
        return new(place.X, place.Y, Popover.Width, Popover.Height);
    }

    [TestMethod]
    public void TheWindowStaysAboveATaskbarThatHidesItself()
    {
        // 자동으로 숨기면 작업 영역은 화면 전체이고, 숨은 동안 아이콘의 자리도 화면 끝으로 밀려난다.
        foreach (var taskbar in new[] { HiddenAtBottom, AtBottom })
        foreach (var icon in new RectInt32?[] { new(1200, taskbar.Y, 48, Thickness), new(1200, taskbar.Y + 12, 48, 48), null })
        {
            var place = Above(icon, Screen, taskbar);
            Assert.AreEqual(AtBottom.Y - Gap, place.Y + place.Height, $"{taskbar.Y} {icon?.Y}");
        }
    }

    [TestMethod]
    public void TheWindowSitsAtTheSameHeightWhenTheTaskbarIsAlwaysShown()
    {
        var place = Above(new(1200, 2500, 48, 48), Screen with { Height = AtBottom.Y }, AtBottom);
        Assert.AreEqual(AtBottom.Y - Gap, place.Y + place.Height);
    }

    [TestMethod]
    public void ATaskbarOnAnotherEdgeIsNotCoveredEither()
    {
        var thickness = Thickness;
        foreach (var (hidden, icon, free) in new (RectInt32, RectInt32, RectInt32)[]
        {
            (new(0, 2 - thickness, 1600, thickness), new(1200, 2 - thickness, 48, 48), new(0, thickness, 1600, 2560 - thickness)),
            (new(2 - thickness, 0, thickness, 2560), new(2 - thickness, 2400, 48, 48), new(thickness, 0, 1600 - thickness, 2560)),
            (new(1598, 0, thickness, 2560), new(1598, 2400, 48, 48), new(0, 0, 1600 - thickness, 2560)),
        })
        {
            Assert.AreEqual(free, WindowPlace.Free(Screen, Screen, hidden));
            var place = Above(icon, Screen, hidden);
            Assert.IsTrue(place.X >= free.X + Gap && place.Y >= free.Y + Gap && place.X + place.Width <= free.X + free.Width - Gap, $"{place.X} {place.Y}");
        }
    }

    [TestMethod]
    public void OnlyTheVisiblePartOfATallerTaskbarCounts()
    {
        var tall = AtBottom with { Y = 2470, Height = 90 };
        Assert.AreEqual(AtBottom, WindowPlace.Seen(tall, new(0, 2470, 83, Thickness)));
        foreach (var start in new RectInt32?[] { null, new(0, 0, 0, 0), new(0, 2488, 83, Thickness) })
            Assert.AreEqual(AtBottom, WindowPlace.Seen(AtBottom, start));
        var atSide = new RectInt32(0, 0, Thickness, 2560);
        Assert.AreEqual(atSide, WindowPlace.Seen(atSide, new(0, 0, Thickness, 66)), "옆에 있으면 시작 단추가 짧은 것이 당연하다.");
    }

    [TestMethod]
    public void TheEdgeOfTheTaskbarIsKnownEvenWhileItIsHidden()
    {
        foreach (var (taskbar, edge) in new[]
        {
            (AtBottom, ScreenEdge.Bottom), (HiddenAtBottom, ScreenEdge.Bottom), (new(0, -70, 1600, 72), ScreenEdge.Top),
            (new(-70, 0, 72, 2560), ScreenEdge.Left), (new(1598, 0, 72, 2560), ScreenEdge.Right),
        })
            Assert.AreEqual(edge, WindowPlace.EdgeOf(taskbar, Screen));
    }

    [TestMethod]
    public void AnIconInTheOverflowWindowIsNotCovered()
    {
        var place = Above(new(1200, 2300, 48, 48), Screen, AtBottom);
        Assert.AreEqual(2300 - Gap, place.Y + place.Height);
    }

    [TestMethod]
    public void TheWindowStaysOnTheScreen()
    {
        Assert.AreEqual(Screen.Width - Gap - Popover.Width, Above(new(1580, 2500, 20, 48), Screen, AtBottom).X);
        Assert.AreEqual(new PointInt32(5, 7), WindowPlace.Inside(new(-40, -40), new(900, 900), new(5, 7, 800, 800)), "영역보다 크면 왼쪽 위를 보인다.");
    }
}
