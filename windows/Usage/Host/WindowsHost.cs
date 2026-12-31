using System.Diagnostics;
using System.Net;

namespace AgentUsage;

/// <summary>Rust 조회 코드가 윈도우에 맡기는 일</summary>
public sealed class WindowsHost(AppPaths paths) : IUsageHost
{
    /// <summary>
    /// 쿠키와 응답을 디스크나 메모리에 남기지 않는다.
    /// .NET의 기본 통신은 claude.ai가 늘 브라우저 확인 페이지로 돌려보내(2026-12-31) 윈도우에 든 WinHTTP로 보낸다.
    /// </summary>
    private static readonly HttpClient Client = new(
        new WinHttpHandler
        {
            CookieUsePolicy = CookieUsePolicy.IgnoreCookies, AutomaticDecompression = DecompressionMethods.All,
            WindowsProxyUsePolicy = WindowsProxyUsePolicy.UseWinInetProxy,
        })
    { Timeout = Timeout.InfiniteTimeSpan };

    private readonly ClaudeCodeCommand claude = new(paths);
    private readonly Antigravity antigravity = new(paths);
    private readonly SwitchRecord switchRecord = new(paths.SwitchRecord);

    public Task<IReadOnlyList<Account>> Accounts() =>
        Task.FromResult<IReadOnlyList<Account>>(
            [.. new AccountDirectory(paths, antigravity).List().Entries.Where(entry => entry.IsShown).Select(entry => entry.Account)]);

    public async Task<HttpAnswer?> Http(HttpQuery query)
    {
        using var request = new HttpRequestMessage(HttpMethod.Get, query.Url) { Version = HttpVersion.Version20 };
        foreach (var header in query.Headers.Where(header => header.Count == 2))
            request.Headers.TryAddWithoutValidation(header[0], header[1]);
        using var limit = new CancellationTokenSource(TimeSpan.FromSeconds(query.TimeoutSeconds));
        try
        {
            using var response = await Client.SendAsync(request, limit.Token);
            var retryAfter = response.Headers.TryGetValues("Retry-After", out var values) ? values.FirstOrDefault() : null;
            return new HttpAnswer((int)response.StatusCode, retryAfter, await response.Content.ReadAsStringAsync(limit.Token));
        }
        catch (Exception exception) when (exception is HttpRequestException or OperationCanceledException or IOException)
        {
            return null;
        }
    }

    public Task<AccessToken> ClaudeToken(Login login) =>
        Task.FromResult(At(login).Token(DateTimeOffset.UtcNow) ?? throw new ProblemException(Problem.LoginExpired));

    public Task RefreshClaudeLogin(Login login) =>
        claude.Refresh(login.Kind == LoginKind.Default ? null : At(login).Folder);

    public Task<string> ClaudeSession(Login login) => 
        Task.FromResult(new WebLogins(paths.WebLogins).SessionKey(login.Reference) ?? throw new ProblemException(Problem.LoginExpired));

    public Task<string?> ClaudeVersion() => claude.Version();

    public Task<CliProgram> CodexCommand() => Task.FromResult(CodexLogin.Command(paths));

    public Task<CliProgram> SignInProgram(Service service) => Task.FromResult(service switch
    {
        Service.Claude => claude.Program(),
        Service.Codex => CodexLogin.Command(paths),
        _ => antigravity.Program(),
    });

    /// <summary>앱은 창 없이 트레이에 켜진다.</summary>
    public Task OpenApp()
    {
        // 스토어에서 받은 앱은 파일을 바로 실행하면 패키지 밖에서 켜져 설정이 다른 자리에 놓인다.
        var start = AppPackage.FamilyName is { } family
            ? new ProcessStartInfo("explorer.exe") { ArgumentList = { $@"shell:AppsFolder\{family}!App" } }
            : new ProcessStartInfo(Path.Combine(AppContext.BaseDirectory, AppPaths.AppName + ".exe"));
        try
        {
            using var started = Process.Start(start);
        }
        catch (System.ComponentModel.Win32Exception)
        {
            throw new ProblemException(Problem.ExecutableNotFound);
        }
        return Task.CompletedTask;
    }

    public Task<string> AntigravityInstallation() => Task.FromResult(antigravity.Installation());

    public Task<string> RunAntigravity(IReadOnlyList<string> arguments, TimeSpan timeout, string? stopsAt) => antigravity.Run(arguments, timeout, stopsAt);

    // 기본 로그인 전환

    public Task<string?> SwitchRecord() => Task.FromResult(switchRecord.Read());

    public Task SaveSwitchRecord(string? text)
    {
        switchRecord.Write(text);
        return Task.CompletedTask;
    }

    public Task<ClaudePlace> ClaudePlace(Login login)
    {
        var claudeLogin = At(login);
        return Task.FromResult(new ClaudePlace(claudeLogin.Folder, claudeLogin.ProfileFile, new("file", claudeLogin.CredentialFile)));
    }

    public Task<RunningPrograms> CodexPrograms()
    {
        var running = AgentUsage.CodexPrograms.Now();
        return Task.FromResult(new RunningPrograms(running.Names, running.Ids));
    }

    public Task<bool> EndCodexPrograms(IReadOnlyList<string> ids) => AgentUsage.CodexPrograms.Now().Only(ids).End(TimeSpan.FromSeconds(5));

    private ClaudeCodeLogin At(Login login)
    {
        if (login.Kind == LoginKind.Default) return ClaudeCodeLogin.Default(paths.Home);
        if (login.Kind == LoginKind.Managed && !AppPaths.IsManaged(login.Reference, paths.ClaudeAccounts))
            throw new ProblemException(Problem.AccountChanged);
        return ClaudeCodeLogin.In(login.Reference);
    }
}
