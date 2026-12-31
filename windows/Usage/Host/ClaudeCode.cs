using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace AgentUsage;

/// <summary>Claude Code 로그인이 든 폴더. 윈도우의 Claude Code는 로그인을 파일에 둔다.</summary>
public sealed record ClaudeCodeLogin(string Folder, string ProfileFile)
{
    /// <summary>만료 직전의 토큰으로 물었다가 실패하지 않게 이만큼 일찍 만료로 본다.</summary>
    private static readonly TimeSpan ExpiryMargin = TimeSpan.FromMinutes(5);

    public string CredentialFile => Path.Combine(Folder, ".credentials.json");

    /// <summary>기본 로그인만 계정 정보를 폴더 밖(홈의 .claude.json)에 둔다.</summary>
    public static ClaudeCodeLogin Default(string home) => new(Path.Combine(home, ".claude"), Path.Combine(home, ".claude.json"));

    public static ClaudeCodeLogin In(string folder) => new(folder, Path.Combine(folder, ".claude.json"));

    /// <summary>로그인이 있으면 그 주인. 토큰은 읽지 않는다.</summary>
    public Owner? Owner()
    {
        if (!File.Exists(CredentialFile) || JsonFile.Read(ProfileFile) is not { } profile) return null;
        if (!profile.TryGetProperty("oauthAccount", out var account) || account.ValueKind != JsonValueKind.Object) return null;
        return new Owner(
            account.Text("accountUuid"), account.Text("organizationUuid"), account.Text("emailAddress"),
            account.Text("organizationName"));
    }

    public AccessToken? Token(DateTimeOffset now)
    {
        if (JsonFile.Read(CredentialFile) is not { } file || !file.TryGetProperty("claudeAiOauth", out var login)) return null;
        if (login.Text("accessToken") is not { } token) return null;
        var expiry = login.TryGetProperty("expiresAt", out var value) && value.TryGetDouble(out var number) ? number : (double?)null;
        var isExpired = expiry is { } milliseconds && now >= DateTimeOffset.UnixEpoch.AddMilliseconds(milliseconds) - ExpiryMargin;
        var parts = string.Join('\x1f', CredentialFile, token, login.Text("refreshToken"), expiry);
        return new AccessToken(token, isExpired, Convert.ToHexStringLower(SHA256.HashData(Encoding.UTF8.GetBytes(parts))));
    }
}

/// <summary>설치된 Claude Code. 로그인을 갱신하고 판을 알려 준다.</summary>
public sealed class ClaudeCodeCommand(AppPaths paths, Func<string?>? find = null)
{
    private static readonly TimeSpan Timeout = TimeSpan.FromSeconds(30);
    private static readonly string[] RefreshArguments =
        ["-p", "/usage", "--safe-mode", "--strict-mcp-config", "--no-session-persistence"];

    private readonly Func<string?> find = find ?? (() => Command.Find(
        [
            Path.Combine(paths.Home, @".local\bin\claude.exe"),
            Path.Combine(paths.Home, @"AppData\Roaming\npm\claude.cmd"),
            Path.Combine(paths.Home, @"AppData\Local\Microsoft\WinGet\Links\claude.exe"),
        ], "claude.exe", "claude.cmd"));

    public bool IsInstalled => find() is not null;

    /// <param name="folder">CLAUDE_CONFIG_DIR. 기본 로그인이면 null이다.</param>
    public async Task Refresh(string? folder)
    {
        var file = Installed();
        var status = await Run(file, ["auth", "status"], folder, Timeout);
        if (status is null || !IsLoggedIn(status.Text, out var isLoggedIn)) throw new ProblemException(Problem.Unavailable);
        if (!isLoggedIn) throw new ProblemException(Problem.LoginExpired);
        var refreshed = await Run(file, RefreshArguments, folder, Timeout);
        if (refreshed?.ExitCode != 0) throw new ProblemException(Problem.Unavailable);
    }

    /// <summary>로그인할 때 실행할 것. 폴더는 로그인마다 따로 정한다.</summary>
    internal CliProgram Program() => new(Installed(), Command.Environment());

    /// <summary>구독 계정으로 로그인했는지. API 키로 로그인하면 사용량을 물을 수 없다.</summary>
    internal async Task<bool> HasSubscription(string folder) => await Run(Installed(), ["auth", "status"], folder, Timeout) is { } status
        && JsonFile.Parse(status.Text) is { ValueKind: JsonValueKind.Object } answer && answer.Text("authMethod") == "claude.ai";

    internal async Task<bool> SignOut(string folder) => await Run(Installed(), ["auth", "logout"], folder, Timeout) is { ExitCode: 0 };

    public async Task<string?> Version()
    {
        if (find() is not { } file || await Run(file, ["--version"], null, TimeSpan.FromSeconds(10)) is not { ExitCode: 0 } output)
            return null;
        var version = output.Text.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries).FirstOrDefault();
        return System.Version.TryParse(version, out var parsed) && parsed.Build >= 0 && parsed.Revision < 0 ? version : null;
    }

    private string Installed() => find() ?? throw new ProblemException(Problem.ExecutableNotFound);

    private Task<Command.Output?> Run(string file, string[] arguments, string? folder, TimeSpan timeout) =>
        Command.Run(
            file, arguments, folder is null ? Command.Environment() : Command.Environment(("CLAUDE_CONFIG_DIR", folder)),
            paths.CommandWork, timeout, endsWithApp: false);

    private static bool IsLoggedIn(string text, out bool isLoggedIn)
    {
        isLoggedIn = false;
        if (JsonFile.Parse(text) is not { ValueKind: JsonValueKind.Object } status) return false;
        if (!status.TryGetProperty("loggedIn", out var value) || value.ValueKind is not (JsonValueKind.True or JsonValueKind.False))
            return false;
        isLoggedIn = value.GetBoolean();
        return true;
    }
}
