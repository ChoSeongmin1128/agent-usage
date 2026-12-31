namespace AgentUsage.Tests;

[TestClass]
public sealed class TaskbarGapTests
{
    private const int Tray = 1177;

    private static TaskbarButton App(int left, int right) => new("Appid: example", left, right);

    [TestMethod]
    public void TheGapRunsFromTheLastButtonToTheTray()
    {
        TaskbarButton[] buttons = [new("StartButton", 12, 78), App(150, 216), App(84, 150), new("SystemTrayIcon", 1180, 1220)];
        Assert.AreEqual(new TaskbarGap(216, Tray), TaskbarGap.Between(buttons, Tray), "읽은 순서와 트레이의 단추는 상관없다.");
    }

    [TestMethod]
    public void ThereIsNoRoomWhenButtonsReachTheTray()
    {
        Assert.AreEqual(0, TaskbarGap.Between([App(84, Tray)], Tray)?.Width);
        Assert.AreEqual(0, TaskbarGap.Between([App(1120, 1186)], Tray)?.Width, "단추가 트레이에 걸쳐 있어도 음수가 되지 않는다.");
    }

    [TestMethod]
    public void WidgetsKeepTheirPlaceBesideTheTray()
    {
        Assert.AreEqual(new TaskbarGap(480, 990), TaskbarGap.Between([App(414, 480), new("WidgetsButton", 990, 1170)], Tray));
        // 가운데로 정렬하면 위젯은 왼쪽 끝에 있다.
        Assert.AreEqual(new TaskbarGap(900, Tray), TaskbarGap.Between([new("WidgetsButton", 6, 180), App(700, 900)], Tray));
    }

    [TestMethod]
    public void TheGapIsUnknownUntilButtonsAreRead()
    {
        Assert.IsNull(TaskbarGap.Between([], Tray));
        Assert.IsNull(TaskbarGap.Between([new("SystemTrayIcon", 1180, 1220)], Tray));
    }
}
