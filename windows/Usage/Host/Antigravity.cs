using System.Security.Cryptography.X509Certificates;

namespace AgentUsage;

/// <summary>AGY는 토큰을 가진 프로그램이라 Google이 서명한 파일만 실행한다.</summary>
public sealed class Antigravity(AppPaths paths, Func<string?>? find = null, Func<string, bool>? isOfficial = null)
{
    private readonly Func<string?> find = find ?? (() =>
        Command.Find([Path.Combine(paths.Home, @"AppData\Local\agy\bin\agy.exe")], "agy.exe"));
    private readonly Func<string, bool> isOfficial = isOfficial ?? IsSignedByGoogle;
    private readonly Lock gate = new();
    private (string Installation, bool IsOfficial)? verified;

    /// <summary>설치된 파일. 없으면 null이다.</summary>
    public string? Executable => find();

    /// <summary>실행할 파일을 가리키는 값. 업데이트하면 바뀐다.</summary>
    public string Installation() => Verified().Installation;

    /// <summary>로그인할 때 실행할 것. 브라우저를 열 수 있게 PATH를 그대로 둔다.</summary>
    public CliProgram Program() => new(Verified().File, Command.Environment(("AGY_CLI_DISABLE_AUTO_UPDATE", "true")));

    public async Task<string> Run(IReadOnlyList<string> arguments, TimeSpan timeout, string? stopsAt = null)
    {
        var file = Verified().File;
        // 로그인되어 있지 않으면 agy가 rundll32로 브라우저 로그인을 연다. 조회할 때마다 창이 뜨지 않게 그것을 찾지 못하게 한다.
        // 맥도 같은 까닭으로 PATH를 좁힌다. 이때 agy는 표준 오류에 로그인하라고 쓰고 기다린다.
        var environment = Command.Environment(("AGY_CLI_DISABLE_AUTO_UPDATE", "true"), ("PATH", Path.GetDirectoryName(file)!));
        var output = await Command.Run(file, arguments, environment, paths.CommandWork, timeout, endsWithApp: true, stopsAt: stopsAt);
        if (output is { IsStopped: true }) throw new ProblemException(Problem.LoginExpired);
        // 실패해도 모델이 답했는지는 출력에 있다.
        if (output is null || output.ExitCode != 0 && output.Text.Length == 0) throw new ProblemException(Problem.ReportFailed);
        return output.Text;
    }

    private (string File, string Installation) Verified()
    {
        var file = find() ?? throw new ProblemException(Problem.ExecutableNotFound);
        var info = new FileInfo(file);
        var installation = $"{file}:{info.Length}:{info.CreationTimeUtc.Ticks}:{info.LastWriteTimeUtc.Ticks}";
        lock (gate)
        {
            // 서명 확인은 파일 전체를 읽어 느리므로 설치가 바뀌었을 때만 한다.
            if (verified?.Installation != installation) verified = (installation, isOfficial(file));
            if (!verified.Value.IsOfficial) throw new ProblemException(Problem.ExecutableRejected);
        }
        return (file, installation);
    }

    private static bool IsSignedByGoogle(string file)
    {
        if (!FileSignature.IsValid(file)) return false;
#pragma warning disable SYSLIB0057 // 서명된 실행 파일에서 인증서를 꺼내는 새 방법이 없다.
        using var certificate = X509Certificate.CreateFromSignedFile(file);
#pragma warning restore SYSLIB0057
        using var signer = new X509Certificate2(certificate);
        return signer.GetNameInfo(X509NameType.SimpleName, forIssuer: false) == "Google LLC";
    }
}
