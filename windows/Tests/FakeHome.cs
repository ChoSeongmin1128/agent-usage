using System.Buffers.Text;
using System.Text;
using System.Text.Json;

namespace AgentUsage.Tests;

/// <summary>가짜 로그인이 든 임시 폴더. 이 PC의 실제 로그인은 읽지 않는다.</summary>
internal sealed class FakeHome : IDisposable
{
    // 시험이 끝난 뒤에 마친 조회가 폴더를 다시 만들 수 있어, 모든 시험이 끝나면 통째로 지운다.
    private static readonly DirectoryInfo All = Directory.CreateTempSubdirectory("agentusage-tests-");
    private readonly DirectoryInfo root = All.CreateSubdirectory(Guid.NewGuid().ToString("N"));

    internal AppPaths Paths { get; }

    internal FakeHome()
    {
        var home = Path.Combine(root.FullName, "home");
        Directory.CreateDirectory(home);
        Paths = new AppPaths(home, Path.Combine(root.FullName, "data"));
    }

    public void Dispose() => root.Delete(recursive: true);

    internal static void DisposeAll() => All.Delete(recursive: true);

    internal string At(params string[] parts) => Path.Combine([Paths.Home, .. parts]);

    internal void Write(string path, object content)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        File.WriteAllText(path, content as string ?? JsonSerializer.Serialize(content));
    }

    internal void AddClaude(string folder, string user, string organization, DateTimeOffset? expiresAt = null, bool isDefault = false)
    {
        var expiry = (expiresAt ?? DateTimeOffset.UtcNow.AddHours(5)).ToUnixTimeMilliseconds();
        Write(Path.Combine(folder, ".credentials.json"), new { claudeAiOauth = new { accessToken = "token-" + user, expiresAt = expiry } });
        Write(isDefault ? At(".claude.json") : Path.Combine(folder, ".claude.json"), new
        {
            oauthAccount = new { accountUuid = user, organizationUuid = organization, emailAddress = user + "@example.com" },
        });
    }

    internal void AddCodex(string folder, string user, string workspace)
    {
        var claims = Base64Url.EncodeToString(Encoding.UTF8.GetBytes($$"""{"email":"{{user}}@example.com"}"""));
        Write(Path.Combine(folder, "auth.json"), new { tokens = new { id_token = $"a.{claims}.b", access_token = "x", account_id = workspace } });
    }
}

/// <summary>서버와 CLI를 대신한다.</summary>
internal class FakeHost : IUsageHost
{
    internal int Used { get; set; } = 24;
    internal Problem? TokenProblem { get; set; }
    internal string? Session { get; set; }
    internal string WebUser { get; set; } = "user";

    public virtual Task<IReadOnlyList<Account>> Accounts() => Task.FromResult<IReadOnlyList<Account>>([]);

    public virtual Task<HttpAnswer?> Http(HttpQuery query)
    {
        if (query.Url.EndsWith("/api/account"))
        {
            var memberships = """[{"organization":{"uuid":"home","name":"집"}},{"organization":{"uuid":"team","name":"팀","capabilities":["raven"]}}]""";
            return Task.FromResult<HttpAnswer?>(new HttpAnswer(200, null, $$"""{"uuid":"{{WebUser}}","email_address":"a@example.com","memberships":{{memberships}}}"""));
        }
        var body = query.Url.EndsWith("profile")
            ? """{"account":{"uuid":"user","email":"a@example.com"},"organization":{"uuid":"org","name":"한글 조직"}}"""
            : $$$"""{"five_hour":{"utilization":{{{Used}}},"resets_at":4000000000},"seven_day":{"utilization":50}}""";
        return Task.FromResult<HttpAnswer?>(new HttpAnswer(200, null, body));
    }

    public Task<AccessToken> ClaudeToken(Login login) =>
        TokenProblem is { } problem ? throw new ProblemException(problem) : Task.FromResult(new AccessToken("token", false, "1"));

    public Task RefreshClaudeLogin(Login login) => throw new ProblemException(Problem.Unavailable);
    public Task<string> ClaudeSession(Login login) => Session is { } key ? Task.FromResult(key) : throw new InvalidOperationException("예상하지 못한 오류");
    public Task<string?> ClaudeVersion() => Task.FromResult<string?>(null);
    public Task<CliProgram> CodexCommand() => throw new ProblemException(Problem.ExecutableNotFound);
    /// <summary>로그인할 때 실행할 명령</summary>
    internal string? Cli { get; set; }
    public Task<CliProgram> SignInProgram(Service service) => Cli is { } file ? Task.FromResult(new CliProgram(file, Command.Environment())) : throw new ProblemException(Problem.Unavailable);
    public Task OpenApp() => Task.CompletedTask;
    public Task<string> AntigravityInstallation() => throw new ProblemException(Problem.ExecutableNotFound);
    public Task<string> RunAntigravity(IReadOnlyList<string> arguments, TimeSpan timeout, string? stopsAt) => throw new ProblemException(Problem.Unavailable);
    public virtual Task<string?> SwitchRecord() => Task.FromResult<string?>(null);
    public virtual Task SaveSwitchRecord(string? text) => Task.CompletedTask;
    public virtual Task<ClaudePlace> ClaudePlace(Login login) => throw new ProblemException(Problem.Unavailable);
    public Task<RunningPrograms> CodexPrograms() => Task.FromResult(new RunningPrograms([], []));
    public Task<bool> EndCodexPrograms(IReadOnlyList<string> ids) => Task.FromResult(false);
}

/// <summary>브라우저 로그인을 흉내 내는 명령. 앱이 정해 준 폴더에 <c>신분.txt</c>에 적힌 사용자로 로그인한다.</summary>
internal sealed class FakeClaude
{
    private readonly FakeHome home;
    internal string Script => home.At("claude.cmd");

    internal FakeClaude(FakeHome home)
    {
        this.home = home;
        home.Write(Script, $"""
            @echo off
            echo %*>>"{home.At("calls.txt")}"
            if "%2"=="login" goto login
            if "%2"=="logout" goto logout
            if exist "%CLAUDE_CONFIG_DIR%\.credentials.json" (echo {"{"}"loggedIn":true,"authMethod":"claude.ai"{"}"}) else (echo {"{"}"loggedIn":false,"authMethod":"none"{"}"})
            exit /b 0
            :login
            echo If the browser didn't open, visit:
            echo https://claude.ai/oauth/authorize?short
            if not exist "{home.At("next")}\.claude.json" (ping -n 30 127.0.0.1 >nul & exit /b 1)
            copy "{home.At("next")}\.credentials.json" "%CLAUDE_CONFIG_DIR%" >nul
            copy "{home.At("next")}\.claude.json" "%CLAUDE_CONFIG_DIR%" >nul
            exit /b 0
            :logout
            if exist "{home.At("offline")}" exit /b 1
            del "%CLAUDE_CONFIG_DIR%\.credentials.json"
            exit /b 0
            """.ReplaceLineEndings("\r\n"));
    }

    /// <summary>다음 로그인에서 브라우저로 고를 계정</summary>
    internal void WillChoose(string user) => home.AddClaude(home.At("next"), user, "team");

    internal ClaudeCodeCommand Command => new(home.Paths, () => Script);
    internal int Calls(string name) => File.ReadLines(home.At("calls.txt")).Count(line => line.Contains(name));
}
