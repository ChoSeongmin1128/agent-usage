namespace AgentUsage.Tests;

[TestClass]
public sealed class PopoverToggleTests
{
    private static TimeSpan At(int milliseconds) => TimeSpan.FromMilliseconds(milliseconds);

    [TestMethod]
    public void OnePressOpensAndTheNextCloses()
    {
        var toggle = new PopoverToggle();
        Assert.AreEqual(PressEffect.Open, toggle.Press(isOpen: false, At(0)), "켜자마자 눌러도 열림");
        Assert.AreEqual(PressEffect.Close, toggle.Press(isOpen: true, At(10)));
    }

    /// <summary>트레이 아이콘을 누르면 초점이 옮겨 가 팝오버가 먼저 닫힌다.</summary>
    [TestMethod]
    public void ThePressThatClosedItDoesNotOpenItAgain()
    {
        var toggle = new PopoverToggle();
        toggle.Closed(At(1_000));
        Assert.AreEqual(PressEffect.Nothing, toggle.Press(isOpen: false, At(1_120)));
        Assert.AreEqual(PressEffect.Open, toggle.Press(isOpen: false, At(1_300)));
    }
}
