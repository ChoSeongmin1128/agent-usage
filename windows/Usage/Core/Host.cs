using System.Text.Json;
using System.Text.Json.Serialization.Metadata;

namespace AgentUsage;

/// <summary>Rust 조회 코드가 운영체제에 맡기는 일. 하지 못하면 <see cref="ProblemException"/>을 던진다.</summary>
public interface IUsageHost
{
    Task<IReadOnlyList<Account>> Accounts();
    Task<HttpAnswer?> Http(HttpQuery query);
    Task<AccessToken> ClaudeToken(Login login);
    Task RefreshClaudeLogin(Login login);
    Task<string> ClaudeSession(Login login);
    Task<string?> ClaudeVersion();
    Task<CliProgram> CodexCommand();
    /// <summary>로그인할 공식 CLI. 없으면 ExecutableNotFound로 답하고, 그러면 Rust가 설치한 뒤 다시 묻는다.</summary>
    Task<CliProgram> SignInProgram(Service service);
    /// <summary>명령이 꺼져 있는 앱에 일을 맡기려고 켠다.</summary>
    Task OpenApp();
    Task<string> AntigravityInstallation();
    /// <param name="stopsAt">표준 오류에 이 글이 나오면 바로 끝내고 LoginExpired로 답한다.</param>
    Task<string> RunAntigravity(IReadOnlyList<string> arguments, TimeSpan timeout, string? stopsAt);
    /// <summary>끝나지 않은 전환의 기록. 토큰이 들어 있다.</summary>
    Task<string?> SwitchRecord();
    /// <summary>null이면 지운다. 다시 읽어 확인한 뒤에 돌아온다.</summary>
    Task SaveSwitchRecord(string? text);
    Task<ClaudePlace> ClaudePlace(Login login);
    /// <summary>Codex 기본 로그인을 쓰고 있는 프로그램</summary>
    Task<RunningPrograms> CodexPrograms();
    /// <summary>이 프로그램만 끝낸다. 모두 끝났으면 참이다.</summary>
    Task<bool> EndCodexPrograms(IReadOnlyList<string> ids);
}

public sealed class ProblemException(Problem problem) : Exception(problem.ToString())
{
    public Problem Problem { get; } = problem;
}

internal static class HostReplies
{
    /// <summary>여기서 예외가 새면 Rust를 지나 앱이 종료된다.</summary>
    internal static string Make(IUsageHost host, ReadOnlySpan<byte> text)
    {
        try
        {
            var request = JsonSerializer.Deserialize(text, CoreJson.Default.HostRequest)!;
            return Task.Run(() => Answer(host, request)).GetAwaiter().GetResult();
        }
        catch (ProblemException exception)
        {
            return Failed(exception.Problem);
        }
        catch (Exception)
        {
            return Failed(Problem.Unavailable);
        }
    }

    private static async Task<string> Answer(IUsageHost host, HostRequest request)
    {
        switch (request.Kind)
        {
            case HostRequestKind.Accounts:
                return Reply(await host.Accounts(), CoreJson.Default.HostReplyIReadOnlyListAccount);
            case HostRequestKind.Http when request.Request is { } query:
                var answer = await host.Http(query) ?? throw new ProblemException(Problem.Unavailable);
                return Reply(answer, CoreJson.Default.HostReplyHttpAnswer);
            case HostRequestKind.ClaudeToken when request.Login is { } login:
                return Reply(await host.ClaudeToken(login), CoreJson.Default.HostReplyAccessToken);
            case HostRequestKind.RefreshClaudeLogin when request.Login is { } login:
                await host.RefreshClaudeLogin(login);
                return Reply(null, CoreJson.Default.HostReplyString);
            case HostRequestKind.ClaudeSession when request.Login is { } login:
                return Reply(await host.ClaudeSession(login), CoreJson.Default.HostReplyString);
            case HostRequestKind.ClaudeVersion:
                return Reply(await host.ClaudeVersion(), CoreJson.Default.HostReplyString);
            case HostRequestKind.CodexCommand:
                return Reply(await host.CodexCommand(), CoreJson.Default.HostReplyCliProgram);
            case HostRequestKind.SignInProgram when request.Service is { } service:
                return Reply(await host.SignInProgram(service), CoreJson.Default.HostReplyCliProgram);
            case HostRequestKind.OpenApp:
                await host.OpenApp();
                return Reply(null, CoreJson.Default.HostReplyString);
            case HostRequestKind.AntigravityInstallation:
                return Reply(await host.AntigravityInstallation(), CoreJson.Default.HostReplyString);
            case HostRequestKind.RunAntigravity:
                var timeout = TimeSpan.FromSeconds(request.TimeoutSeconds);
                return Reply(await host.RunAntigravity(request.Arguments ?? [], timeout, request.StopsAt), CoreJson.Default.HostReplyString);
            case HostRequestKind.SwitchRecord:
                return Reply(await host.SwitchRecord(), CoreJson.Default.HostReplyString);
            case HostRequestKind.SaveSwitchRecord:
                await host.SaveSwitchRecord(request.Text);
                return Reply(null, CoreJson.Default.HostReplyString);
            case HostRequestKind.ClaudePlace when request.Login is { } login:
                return Reply(await host.ClaudePlace(login), CoreJson.Default.HostReplyClaudePlace);
            case HostRequestKind.CodexPrograms:
                return Reply(await host.CodexPrograms(), CoreJson.Default.HostReplyRunningPrograms);
            case HostRequestKind.EndCodexPrograms:
                return Reply(await host.EndCodexPrograms(request.Ids ?? []), CoreJson.Default.HostReplyBoolean);
            // 윈도우의 Claude Code는 로그인을 파일에 두어 키체인을 읽고 쓰는 일이 없다.
            default:
                throw new ProblemException(Problem.Unavailable);
        }
    }

    private static string Reply<T>(T? value, JsonTypeInfo<HostReply<T>> type) =>
        JsonSerializer.Serialize(new HostReply<T>(value), type);

    private static string Failed(Problem problem) =>
        JsonSerializer.Serialize(new HostReply<string>(Problem: problem), CoreJson.Default.HostReplyString);
}
