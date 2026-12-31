using System.Diagnostics;

namespace AgentUsage.Tests;

[TestClass]
public sealed class CommandTests
{
    private static readonly string Shell = Environment.GetEnvironmentVariable("ComSpec")!;
    private readonly FakeHome home = new();

    [TestCleanup]
    public void CleanUp() => home.Dispose();

    private Task<Command.Output?> Run(string line, double seconds, bool endsWithApp = false) =>
        Command.Run(Shell, ["/c", line], Command.Environment(("NAME", "value")), home.Paths.CommandWork, TimeSpan.FromSeconds(seconds), endsWithApp);

    [TestMethod]
    public async Task ReadsTheOutputAndTheExitCode()
    {
        home.Write(Path.Combine(home.Paths.CommandWork, "text"), "한글");
        var output = await Run("type text & echo %NAME%& exit 3", 10);
        Assert.AreEqual((3, "한글value"), (output!.ExitCode, output.Text.Trim()));
        Assert.IsNull(await Command.Run(home.At("없음.exe"), [], Command.Environment(), home.Paths.CommandWork, TimeSpan.FromSeconds(1), false));
    }

    [TestMethod]
    [DataRow(true)]
    [DataRow(false)]
    public async Task ASlowCommandIsEndedWithItsChildren(bool endsWithApp)
    {
        var started = Stopwatch.GetTimestamp();
        var mark = $"127.0.0.{Random.Shared.Next(2, 250)}";
        Assert.IsNull(await Run($"ping -n 60 {mark} > nul", 1.5, endsWithApp));
        Assert.IsTrue(Stopwatch.GetElapsedTime(started) < TimeSpan.FromSeconds(10));
        for (var tries = 0; tries < 100 && Pings(mark) > 0; tries++) await Task.Delay(50);
        Assert.AreEqual(0, Pings(mark));
    }

    private static int Pings(string mark)
    {
        using var search = Process.Start(new ProcessStartInfo("powershell", ["-NoProfile", "-Command",
            $"@(Get-CimInstance Win32_Process -Filter \"Name='PING.EXE'\" | Where-Object CommandLine -like '*{mark}*').Count"])
        { RedirectStandardOutput = true, CreateNoWindow = true })!;
        return int.Parse(search.StandardOutput.ReadToEnd());
    }

    [TestMethod]
    public void TheUsersKeysAreNotPassedOn()
    {
        Environment.SetEnvironmentVariable("ANTHROPIC_API_KEY", "x");
        var environment = Command.Environment(("CODEX_HOME", @"C:\a"));
        Assert.IsFalse(environment.ContainsKey("ANTHROPIC_API_KEY"));
        Assert.IsTrue(environment.ContainsKey("SystemRoot"));
        Assert.AreEqual(@"C:\a", environment["codex_home"]);
    }

    [TestMethod]
    public void OnlyASignedFileIsRunAsAgy()
    {
        Assert.IsTrue(FileSignature.IsValid(Environment.ProcessPath!) || FileSignature.IsValid(Path.Combine(Environment.SystemDirectory, @"..\explorer.exe")));
        var fake = home.At("agy.exe");
        home.Write(fake, "서명 없음");
        Assert.IsFalse(FileSignature.IsValid(fake));
        var checks = 0;
        var agy = new Antigravity(home.Paths, () => fake, _ => ++checks > 1);
        Assert.AreEqual(Problem.ExecutableRejected, Assert.ThrowsExactly<ProblemException>(() => agy.Installation()).Problem);
        Assert.ThrowsExactly<ProblemException>(() => agy.Installation());
        Assert.AreEqual(1, checks, "설치가 그대로면 다시 확인하지 않음");
        home.Write(fake, "업데이트함");
        StringAssert.Contains(agy.Installation(), fake);
        Assert.AreEqual(2, checks);
    }

    [TestMethod]
    public async Task AntigravityCannotFindAProgramThatOpensABrowser()
    {
        var fake = home.At("bin", "agy.cmd");
        home.Write(fake, "@echo %PATH%");
        var output = await new Antigravity(home.Paths, () => fake, _ => true).Run([], TimeSpan.FromSeconds(10));
        Assert.AreEqual(home.At("bin"), output.Trim());
    }

    [TestMethod]
    public async Task ASignedOutAntigravityIsNotWaitedFor()
    {
        var fake = home.At("bin", "agy.cmd");
        home.Write(fake, "@echo Authentication required. Please visit the URL to log in: 1>&2\r\n@%SystemRoot%\\System32\\ping.exe -n 30 127.0.0.1 >nul");
        var clock = System.Diagnostics.Stopwatch.StartNew();
        var agy = new Antigravity(home.Paths, () => fake, _ => true);
        var problem = await Assert.ThrowsExactlyAsync<ProblemException>(() => agy.Run([], TimeSpan.FromSeconds(25), "Authentication required"));
        Assert.AreEqual(Problem.LoginExpired, problem.Problem);
        Assert.IsLessThan(15, clock.Elapsed.TotalSeconds);
    }
}
