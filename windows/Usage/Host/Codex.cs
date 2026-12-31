using System.Buffers.Text;
using System.Text.Json;

namespace AgentUsage;

/// <summary>CODEX_HOME 폴더 하나의 로그인</summary>
public static class CodexLogin
{
    /// <summary>
    /// 표시용으로만 id_token의 이메일을 읽고 서명은 확인하지 않는다.
    /// 같은 이메일이 여러 워크스페이스에 있으므로 워크스페이스까지 합쳐 계정을 가린다.
    /// </summary>
    public static Owner? Owner(string folder)
    {
        if (JsonFile.Read(Path.Combine(folder, "auth.json")) is not { } file) return null;
        if (!file.TryGetProperty("tokens", out var tokens) || tokens.ValueKind != JsonValueKind.Object) return null;
        var email = tokens.Text("id_token") is { } token ? Claims(token)?.Text("email") : null;
        return new Owner(email, tokens.Text("account_id"), email);
    }

    private static JsonElement? Claims(string token)
    {
        var parts = token.Split('.');
        if (parts.Length != 3 || !Base64Url.IsValid(parts[1])) return null;
        return JsonFile.Parse(System.Text.Encoding.UTF8.GetString(Base64Url.DecodeFromChars(parts[1]))) is
            { ValueKind: JsonValueKind.Object } claims ? claims : null;
    }

    public static CliProgram Command(AppPaths paths)
    {
        var file = AgentUsage.Command.Find(
            [
                Path.Combine(paths.Home, @"AppData\Local\Programs\OpenAI\Codex\bin\codex.exe"),
                Path.Combine(paths.Home, @"AppData\Roaming\npm\codex.cmd"),
                Path.Combine(paths.Home, @"AppData\Local\Microsoft\WinGet\Links\codex.exe"),
            ], "codex.exe", "codex.cmd") ?? throw new ProblemException(Problem.ExecutableNotFound);
        return new CliProgram(file, AgentUsage.Command.Environment());
    }
}
