namespace AgentUsage.Tests;

/// <summary>규칙은 Rust 시험이 본다. 여기서는 C#과 Rust 사이를 오가는 값과 글자를 본다.</summary>
[TestClass]
public sealed class UsageCoreTests
{
    private readonly FakeHome home = new();
    private readonly FakeHost host = new();
    private UsageCore Core => new(home.Paths.Usage, host);

    private static readonly Account Claude = new(
        "claude:user|org", Service.Claude, "회사 계정", new Owner("user", "org"), [new Login(LoginKind.Default, @"C:\가짜\.claude")]);

    [TestCleanup]
    public void CleanUp() => home.Dispose();

    [TestMethod]
    public async Task AReadingCrossesTheBorder()
    {
        var answer = await Core.Ask(Claude, Access.Refresh);
        Assert.AreEqual(OutcomeKind.Fetched, answer!.Outcome.Kind);
        Assert.AreEqual("회사 계정", answer.Account.Name);
        Assert.AreEqual("한글 조직", answer.Account.Owner.OrganizationName);
        var limit = answer.Record.Reading!.Limits[0];
        Assert.AreEqual(24, limit.UsedPercent);
        Assert.AreEqual(DateTimeOffset.FromUnixTimeSeconds(4_000_000_000), limit.ResetsAt);
        Assert.IsTrue((DateTimeOffset.UtcNow - answer.Record.Reading.FetchedAt).Duration() < TimeSpan.FromSeconds(30));

        var contents = await Core.Contents();
        Assert.AreEqual(24, contents.Records[Claude.Id].Reading!.Limits[0].UsedPercent);
        Assert.AreEqual(OutcomeKind.Recent, (await Core.Ask(Claude, Access.Refresh))!.Outcome.Kind);
    }

    [TestMethod]
    public async Task AProblemKeepsItsKindAndAnUnexpectedErrorDoesNotEndTheApp()
    {
        host.TokenProblem = Problem.LoginExpired;
        var answer = await Core.Ask(Claude, Access.Refresh);
        Assert.AreEqual(new Outcome(OutcomeKind.Failed, Problem: Problem.LoginExpired), answer!.Outcome);
        var web = Claude with { Id = "web", Logins = [new Login(LoginKind.Web, "1")] };
        Assert.AreEqual(Problem.Unavailable, (await Core.Ask(web, Access.Refresh))!.Outcome.Problem);
    }

    [TestMethod]
    public async Task TheNextCheckFollowsHowTheAppIsUsed()
    {
        Assert.IsTrue(await Core.SelectMenuBarAccount(Service.Claude, Claude.Id));
        await Core.Ask(Claude, Access.Refresh);
        var never = new Attention(false, null, new Dictionary<string, DateTimeOffset>(), new Dictionary<string, DateTimeOffset>(), []);
        async Task<double> Wait(Attention attention) =>
            ((await Core.NextChecks([Claude], attention)).WakeAt!.Value - DateTimeOffset.UtcNow).TotalSeconds;
        Assert.AreEqual(1_800, await Wait(never), 30);
        Assert.AreEqual(900, await Wait(never with { PopoverOpenedAt = DateTimeOffset.UtcNow.AddHours(-3) }), 30);
        Assert.IsNull((await Core.NextChecks([Claude], never with { Busy = [Claude.Id] })).WakeAt, "묻고 있는 계정 때문에 깨어나지 않음");
        Assert.AreEqual(Claude.Id, (await Core.Contents()).MenuBar["claude"]);
        Assert.IsTrue(await Core.Forget(Claude.Id));
        Assert.IsEmpty((await Core.Contents()).Records);
    }

    [TestMethod]
    public async Task ManyQuestionsAtOnceDoNotWaitForEachOther()
    {
        var accounts = Enumerable.Range(0, 24).Select(index => Claude with
        {
            Id = $"claude:{index}", Owner = new Owner(), Logins = [new Login(LoginKind.Folder, $@"C:\가짜\{index}")],
        });
        var answers = await Task.WhenAll(accounts.Select(account => Core.Ask(account, Access.Refresh)));
        Assert.IsTrue(answers.All(answer => answer!.Outcome.Kind == OutcomeKind.Fetched));
        Assert.HasCount(24, (await Core.Contents()).Records);
    }

    [TestMethod]
    public async Task AScreenAndItsAlertsCrossTheBorder()
    {
        host.Used = 85;
        var record = (await Core.Ask(Claude, Access.Refresh))!.Record;
        var situation = new Situation(
            [Claude], new Dictionary<string, UsageRecord> { [Claude.Id] = record }, new Dictionary<string, string>(),
            new Dictionary<string, NextCheck>(), []);
        var style = new ScreenStyle(Measure.Remaining, ResetTime.Hour12, BarLimits.Both, [ScreenItem.FiveHour, ScreenItem.Weekly]);
        var row = UsageRules.Rows(situation, style, DateTimeOffset.UtcNow).Single();
        Assert.AreEqual(("15%", Level.Warning), (row.FiveHour!.Percent, row.FiveHour.Level));
        Assert.HasCount(2, row.Bar.Gauges);
        Assert.StartsWith("Claude 회사 계정 5시간 15% 남음", row.Bar.Spoken);

        var soon = DateTimeOffset.UtcNow.AddDays(1);
        var credits = new ResetCredits(3, soon, soon, [new("all", 2, soon), new("five_hour", 1, null)]);
        var records = new Dictionary<string, UsageRecord> { [Claude.Id] = record with { Reading = record.Reading! with { ResetCredits = credits } } };
        style = style with { Items = [ScreenItem.ResetCredits], BarCredits = true };
        row = UsageRules.Rows(situation with { Records = records }, style, DateTimeOffset.UtcNow).Single();
        CollectionAssert.AreEqual(new[] { "2개", "1개" }, row.Extras.Select(extra => extra.Value).ToArray());
        Assert.AreEqual(new BarCredits("↺3", true), row.Bar.Credits);

        var limit = record.Reading!.Limits[0];
        var memory = new Dictionary<string, AlertMemory> { [limit.Id] = new(50, limit.ResetsAt, null, limit.Title) };
        var alerts = UsageRules.Alerts(Service.Claude, record.Reading, memory, new AlertChoice([20, 10], false, ResetTime.Hour24))!;
        Assert.StartsWith("5시간 15% 남음", alerts.Lines.Single());
        Assert.AreEqual(20, alerts.Memory[limit.Id].AlertedAt);
        Assert.AreEqual(ScreenItem.FiveHour, alerts.Memory[limit.Id].Item);
        Assert.IsEmpty(UsageRules.Alerts(Service.Claude, record.Reading, alerts.Memory, new AlertChoice([20, 10], false, ResetTime.Hour24))!.Lines);
        IReadOnlyList<string> Told(AppPreferences preferences) => UsageRules.Alerts(Service.Claude, record.Reading!, memory, preferences.Alerts)!.Lines;
        Assert.StartsWith("5시간 85% 사용", Told(new() { Measure = Measure.Used }).Single());
        Assert.IsEmpty(Told(new() { AlertServices = [Service.Codex] }));
        Assert.IsEmpty(Told(new() { AlertItems = [ScreenItem.Weekly] }));
    }
}
