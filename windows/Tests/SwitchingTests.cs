using System.Diagnostics;
using System.Text.Json;

namespace AgentUsage.Tests;

/// <summary>바꾸는 순서와 되돌리기는 core/tests/switching.rs가 확인한다. 여기서는 앱과 이어지는 곳을 본다.</summary>
[TestClass]
public sealed class SwitchingTests
{
    private readonly FakeHome home = new();

    [TestCleanup]
    public void CleanUp() => home.Dispose();

    /// <summary>토큰의 주인을 알려 주고, 전환 기록은 실제 파일에 둔다.</summary>
    private sealed class Server(FakeHome home) : FakeHost
    {
        private readonly SwitchRecord record = new(home.Paths.SwitchRecord);

        internal bool IsOffline { get; set; }

        public override Task<HttpAnswer?> Http(HttpQuery query)
        {
            var user = query.Headers.First(header => header[0] == "Authorization")[1].Split("token-")[1];
            var body = $$$"""{"account":{"uuid":"{{{user}}}","email":"{{{user}}}@example.com"},"organization":{"uuid":"team"}}""";
            return Task.FromResult(IsOffline ? null : new HttpAnswer(200, null, body));
        }

        public override Task<string?> SwitchRecord() => Task.FromResult(record.Read());

        public override Task SaveSwitchRecord(string? text)
        {
            record.Write(text);
            return Task.CompletedTask;
        }

        public override Task<ClaudePlace> ClaudePlace(Login login) => new WindowsHost(home.Paths).ClaudePlace(login);
    }

    private (AccountManager Accounts, UsageMonitor Monitor) Make(FakeHost server)
    {
        var core = new UsageCore(home.Paths.Usage, server);
        var monitor = new UsageMonitor(core, new ActivityMonitor(home.Paths));
        var logins = new ManagedLogins(home.Paths, new FakeClaude(home).Command, _ => Assert.Fail());
        return (new AccountManager(home.Paths, new AccountDirectory(home.Paths, new Antigravity(home.Paths, find: () => null)), core, monitor, logins), monitor);
    }

    private static string DefaultOf(AccountManager accounts) =>
        accounts.Entries.Single(entry => entry.Account.Logins.Any(login => login.Kind == LoginKind.Default)).Account.Name;

    private string TokenIn(string folder) =>
        JsonDocument.Parse(File.ReadAllText(Path.Combine(folder, ".credentials.json"))).RootElement.GetProperty("claudeAiOauth").GetProperty("accessToken").GetString()!;

    [TestMethod]
    public void TheChosenLoginBecomesTheDefaultAndAChangeByOthersIsTold() => OneThread.Run(async () =>
    {
        home.AddClaude(home.At(".claude"), "a", "team", isDefault: true);
        home.AddClaude(home.At(".claude-b"), "b", "team");
        var server = new Server(home) { IsOffline = true };
        var (accounts, monitor) = Make(server);
        using var _ = monitor;
        var told = new List<string>();
        accounts.Reverted += told.Add;
        await accounts.Find();
        var chosen = accounts.Entries.Single(entry => entry.Exchange is not null);
        Assert.AreEqual("b@example.com", chosen.Account.Name);
        Assert.IsNotNull(chosen.Exchange);
        var plan = await accounts.PlanSwitch(chosen.Account);
        Assert.AreEqual(("터미널에서 쓰는 Claude 로그인을 바꿀까요?", "바꾸기", 0), (plan!.Title, plan.Confirm, plan.Programs.Count));

        StringAssert.StartsWith(await accounts.Switch(chosen.Account, []), "계정을 확인하지 못해");
        Assert.AreEqual(("a@example.com", "token-a"), (DefaultOf(accounts), TokenIn(home.At(".claude"))));

        server.IsOffline = false;
        Assert.IsNull(await accounts.Switch(chosen.Account, []));
        Assert.AreEqual("b@example.com", DefaultOf(accounts));
        Assert.AreEqual(("token-b", "token-a"), (TokenIn(home.At(".claude")), TokenIn(home.At(".claude-b"))));
        Assert.AreEqual(RecoveryKind.Settled, (await accounts.RecoverSwitch()).Kind);
        Assert.IsFalse(File.Exists(home.Paths.SwitchRecord));
        Assert.IsEmpty(told);

        home.AddClaude(home.At(".claude"), "a", "team", isDefault: true);
        await accounts.Find();
        await accounts.Find();
        CollectionAssert.AreEqual(new[] { "Claude 터미널 로그인이 b@example.com 계정에서 a@example.com 계정으로 바뀌었습니다." }, told);
    });

    [TestMethod]
    public void ARecordThatCannotBeReadIsAskedAbout() => OneThread.Run(async () =>
    {
        home.Write(home.Paths.SwitchRecord, "깨진 기록");
        var (accounts, monitor) = Make(new Server(home));
        using var _ = monitor;
        Assert.AreEqual("기록 지우기", (await accounts.RecoverSwitch()).Prompt!.Confirm);
        await accounts.DiscardSwitch();
        Assert.AreEqual(RecoveryKind.Settled, (await accounts.RecoverSwitch()).Kind);
    });

    [TestMethod]
    public void TheRecordIsNotReadableAsText()
    {
        var record = new SwitchRecord(home.Paths.SwitchRecord);
        Assert.IsNull(record.Read());
        record.Write("비밀 token");
        Assert.AreEqual("비밀 token", record.Read());
        Assert.DoesNotContain("token", File.ReadAllText(home.Paths.SwitchRecord));
        record.Write(null);
        record.Write(null);
        Assert.IsNull(record.Read());
    }

    [TestMethod]
    public void ProgramsStartedByThisAppOrInsideTheDesktopAppAreNotTerminals()
    {
        const string package = @"C:\Program Files\WindowsApps\OpenAI.Codex_26.1_x64__2p2nqsd0c76g0\app\";
        CodexPrograms.Entry[] programs =
        [
            new(10, 1, package + "ChatGPT.exe"), new(11, 10, package + "ChatGPT.exe"), new(12, 10, package + @"resources\codex.exe"),
            new(20, 1, @"C:\Users\me\codex.exe"), new(21, 1, @"C:\Other\ChatGPT.exe"), new(22, 1, "codexbar.exe"),
            new(30, 500, "cmd.exe"), new(31, 30, "node.exe"), new(32, 31, @"C:\npm\CODEX.EXE"),
            // 번호가 다시 쓰여 부모가 도는 경우
            new(40, 41, @"C:\npm\codex.exe"), new(41, 40, "node.exe"),
        ];
        var found = CodexPrograms.In(programs, own: 500);
        CollectionAssert.AreEqual(new[] { 10, 11 }, found.Apps.ToArray());
        CollectionAssert.AreEqual(new[] { 20, 40 }, found.Terminals.Select(terminal => terminal.Id).ToArray());
        CollectionAssert.AreEqual(new[] { "ChatGPT 앱", "터미널의 codex 2개" }, found.Names.ToArray());
        Assert.IsEmpty(CodexPrograms.In([], own: 500).Names);
        CollectionAssert.AreEqual(new[] { 40 }, found.Only(["40:0", "20:7"]).Terminals.Select(terminal => terminal.Id).ToArray(), "번호가 같아도 나중에 켠 것은 끝내지 않는다");
        Assert.IsEmpty(found.Only(["40:0"]).Apps);
    }

    /// <summary>이 PC에서 실제로 돌고 있는 Codex는 읽기만 하고 끝내지 않는다.</summary>
    [TestMethod]
    public async Task ProgramsAreEndedByNumber()
    {
        var isAppRunning = Process.GetProcessesByName("ChatGPT").Any(process => process.MainModule?.FileName.Contains(@"\OpenAI.Codex_") == true);
        Assert.AreEqual(isAppRunning, CodexPrograms.Now().Apps.Count > 0);
        using var program = Process.Start(new ProcessStartInfo("ping", "-n 60 127.0.0.1") { CreateNoWindow = true, UseShellExecute = false })!;
        Assert.IsTrue(await new CodexPrograms([], [new(program.Id, 1, "ping.exe")]).End(TimeSpan.FromSeconds(1)));
        Assert.IsTrue(program.HasExited);
        Assert.IsTrue(await new CodexPrograms([program.Id], []).End(TimeSpan.FromSeconds(1)), "이미 끝난 것은 기다리지 않는다");
    }
}
