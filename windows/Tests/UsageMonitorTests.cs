using System.Collections.Concurrent;

namespace AgentUsage.Tests;

[TestClass]
public sealed class UsageMonitorTests
{
    private readonly FakeHome home = new();
    private readonly FakeHost host = new();
    private static readonly ScreenStyle Style = new AppPreferences().Style;

    [TestCleanup]
    public void CleanUp() => home.Dispose();

    private static Account Claude(string name) => new(
        "claude:" + name, Service.Claude, name, new Owner("user", "org"), [new Login(LoginKind.Folder, @"C:\가짜\" + name)]);

    private UsageMonitor Monitor() => new(new UsageCore(home.Paths.Usage, host), new ActivityMonitor(home.Paths));

    private static async Task Until(string what, Func<bool> isDone)
    {
        for (var tries = 0; tries < 500 && !isDone(); tries++) await Task.Delay(10);
        Assert.IsTrue(isDone(), what);
    }

    [TestMethod]
    public void AccountsAreReadWithoutBeingAsked() => OneThread.Run(async () =>
    {
        using var monitor = Monitor();
        var read = new List<string>();
        monitor.Read += (account, _) => read.Add(account.Name);
        await monitor.Start();
        monitor.Show([Claude("a"), Claude("b"), Claude("c")]);
        await Until("처음 보는 계정은 바로 조회", () => read.Count == 3 && monitor.Checking.Count == 0);
        await Until("다음 조회 시각", () => monitor.NextChecks.Values.All(next => next.At > DateTimeOffset.UtcNow.AddMinutes(4)));
        var rows = monitor.Rows(Style);
        Assert.AreEqual("76%", rows[0].FiveHour!.Percent);
        CollectionAssert.AreEqual(new[] { true, false, false }, rows.Select(row => row.IsInMenuBar).ToArray());
        await monitor.SelectForBar(Claude("b"));
        CollectionAssert.AreEqual(new[] { false, true, false }, monitor.Rows(Style).Select(row => row.IsInMenuBar).ToArray());
        Assert.HasCount(3, read, "같은 값을 두 번 알리지 않음");
    });

    [TestMethod]
    public void AReadingFromTheCommandLineAppears() => OneThread.Run(async () =>
    {
        using var monitor = Monitor();
        await monitor.Start();
        await new UsageCore(home.Paths.Usage, new FakeHost { Used = 60 }).Ask(Claude("b"), Access.Refresh);
        await Until("다른 프로세스가 쓴 기록", () => monitor.Contents.Records.ContainsKey("claude:b"));
        double? used = null;
        monitor.Read += (_, reading) => used = reading.Limits[0].UsedPercent;
        monitor.Show([Claude("b")]);
        Assert.AreEqual(60, used);
        Assert.AreEqual("40%", monitor.Rows(Style)[0].FiveHour!.Percent);
    });

    [TestMethod]
    public void UsingAServiceMakesTheNextCheckSooner() => OneThread.Run(async () =>
    {
        using var monitor = Monitor();
        var sessions = Directory.CreateDirectory(home.At(".claude", "projects", "a"));
        await monitor.Start();
        monitor.Show([Claude("a")]);
        await Until("첫 조회", () => monitor.NextChecks.TryGetValue("claude:a", out var next) && next.At > DateTimeOffset.UtcNow.AddMinutes(20));
        await File.WriteAllTextAsync(Path.Combine(sessions.FullName, "session.jsonl"), "{}");
        await Until("쓰는 중", () => monitor.NextChecks["claude:a"].At < DateTimeOffset.UtcNow.AddMinutes(6));
    });

    [TestMethod]
    public void AnAlertIsToldOnceEvenAfterARestart() => OneThread.Run(async () =>
    {
        var told = new List<string>();
        var account = Claude("a");
        async Task Read(int used)
        {
            var record = await new UsageCore(Path.Combine(home.Paths.Data, Guid.NewGuid().ToString()), new FakeHost { Used = used }).Ask(account, Access.Refresh);
            new UsageAlerts(home.Paths.AlertMemory, (title, body) => told.Add($"{title}: {body}"))
                .Read(account, record!.Record.Reading!, new AppPreferences().Alerts);
        }
        await Read(50);
        await Read(85);
        await Read(85);
        Assert.StartsWith("Claude a: 5시간 15% 남음", told.Single());
    });

    [TestMethod]
    public void OneUnknownPreferenceKeepsTheOthers()
    {
        home.Write(home.Paths.Preferences, """{"bar_shape":"hexagon","bar_limits":"both","measure":"used","alerts_at_remaining":[5]}""");
        var store = new PreferenceStore(home.Paths.Preferences);
        Assert.AreEqual((BarShape.Ring, BarLimits.Both, Measure.Used), (store.Current.BarShape, store.Current.BarLimits, store.Current.Measure));
        Assert.AreEqual(5, store.Current.AlertsAtRemaining.Single());
        var changes = 0;
        store.Changed += () => changes++;
        store.Change(preferences => preferences with { ShowsBar = false });
        store.Change(preferences => preferences with { ShowsBar = false });
        Assert.AreEqual(1, changes);
        Assert.IsFalse(new PreferenceStore(home.Paths.Preferences).Current.ShowsBar);
    }

    [TestMethod]
    public void OnlyNewUsersStartWithTheTable()
    {
        PopoverPreset Opened() => PreferenceStore.Open(home.Paths).Current.PopoverPreset;
        Assert.AreEqual(PopoverPreset.Table, Opened());
        Assert.AreEqual(PopoverPreset.Table, Opened());

        // 설정을 한 번도 바꾸지 않아 파일이 없는 사람과, 파일에 모양이 없는 사람은 쓰던 모양 그대로다.
        File.Delete(home.Paths.Preferences);
        Assert.AreEqual(PopoverPreset.Compact, Opened());
        home.Write(home.Paths.Preferences, """{"measure":"used"}""");
        Assert.AreEqual(PopoverPreset.Compact, Opened());
        home.Write(home.Paths.Preferences, """{"popover_preset":"strip"}""");
        Assert.AreEqual(PopoverPreset.Strip, Opened());
    }
}

/// <summary>화면 스레드처럼 이어지는 일을 한 스레드에서 차례로 돌린다.</summary>
internal sealed class OneThread : SynchronizationContext
{
    private readonly BlockingCollection<(SendOrPostCallback Work, object? State)> queue = [];

    public override void Post(SendOrPostCallback work, object? state)
    {
        try
        {
            queue.Add((work, state));
        }
        catch (InvalidOperationException)
        {
            // 시험이 끝난 뒤에 돌아온 일
        }
    }

    internal static void Run(Func<Task> body)
    {
        var (previous, context) = (Current, new OneThread());
        SetSynchronizationContext(context);
        try
        {
            var task = body();
            task.ContinueWith(_ => context.Post(_ => context.queue.CompleteAdding(), null), TaskScheduler.Default);
            foreach (var (work, state) in context.queue.GetConsumingEnumerable()) work(state);
            task.GetAwaiter().GetResult();
        }
        finally
        {
            SetSynchronizationContext(previous);
        }
    }
}
