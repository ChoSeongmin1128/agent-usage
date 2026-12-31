namespace AgentUsage.Tests;

[TestClass]
public sealed class AppUpdatesTests
{
    private sealed class FakeStore : IUpdateSource
    {
        internal Func<bool> Answer { get; set; } = () => true;
        internal List<bool> Installs { get; } = [];
        internal TaskCompletionSource? Installing { get; set; }

        public bool InstallsSilently { get; set; } = true;
        public Task<bool> HasUpdate() => Task.FromResult(Answer());

        public async Task<bool> Install(bool silently)
        {
            Installs.Add(silently);
            if (Installing is not null) await Installing.Task;
            return true;
        }
    }

    [TestMethod]
    public async Task ANewVersionWaitsUntilTheScreensAreClosed()
    {
        var (store, isIdle) = (new FakeStore(), false);
        using var updates = new AppUpdates(store, () => isIdle, Task.CompletedTask);
        await updates.InstallIfIdle();
        Assert.IsEmpty(store.Installs, "새 버전이 없으면 설치하지 않는다.");

        Assert.IsTrue(await updates.Check());
        Assert.IsTrue(updates.IsReady, "메뉴에 나온다.");
        await updates.InstallIfIdle();
        Assert.IsEmpty(store.Installs);

        isIdle = true;
        await updates.InstallIfIdle();
        CollectionAssert.AreEqual(new[] { true }, store.Installs);
    }

    [TestMethod]
    public async Task AnInstallWaitsUntilWindowsWouldOpenTheAppAgain()
    {
        var (store, isIdle, comesBack) = (new FakeStore(), true, new TaskCompletionSource());
        using var updates = new AppUpdates(store, () => isIdle, comesBack.Task);
        await updates.Check();
        var whenIdle = updates.InstallIfIdle();
        var byHand = updates.Install();
        Assert.IsEmpty(store.Installs);

        // 기다리는 사이 사용자가 화면을 열었으면 저절로 설치하지 않는다.
        isIdle = false;
        comesBack.SetResult();
        await whenIdle;
        Assert.IsTrue(await byHand);
        CollectionAssert.AreEqual(new[] { true }, store.Installs);
    }

    [TestMethod]
    public async Task WindowsAsksOnlyWhenTheUserStartsIt()
    {
        var store = new FakeStore { InstallsSilently = false };
        using var updates = new AppUpdates(store, () => true, Task.CompletedTask);
        await updates.Check();
        await updates.InstallIfIdle();
        Assert.IsEmpty(store.Installs);
        await updates.Install();
        CollectionAssert.AreEqual(new[] { false }, store.Installs);
    }

    [TestMethod]
    public async Task AFailedCheckKeepsWhatWasFound()
    {
        var store = new FakeStore();
        using var updates = new AppUpdates(store, () => false, Task.CompletedTask);
        await updates.Check();
        store.Answer = () => throw new InvalidOperationException();
        Assert.IsNull(await updates.Check());
        Assert.IsTrue(updates.IsReady);
        store.Answer = () => false;
        Assert.IsFalse(await updates.Check());
        Assert.IsFalse(updates.IsReady);
    }

    [TestMethod]
    public async Task OneInstallRunsAtATimeAndAFailureCanBeRetried()
    {
        var store = new FakeStore { Installing = new() };
        using var updates = new AppUpdates(store, () => true, Task.CompletedTask);
        await updates.Check();
        var first = updates.Install();
        await updates.Install();
        Assert.HasCount(1, store.Installs);
        store.Installing.SetException(new IOException());
        Assert.IsFalse(await first, "하지 못했다고 알린다.");
        store.Installing = null;
        Assert.IsTrue(await updates.Install());
        Assert.HasCount(2, store.Installs);
    }
}
