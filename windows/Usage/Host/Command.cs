using System.Diagnostics;
using System.Text;

namespace AgentUsage;

/// <summary>공식 CLI를 창 없이 실행한다.</summary>
public static class Command
{
    /// <param name="IsStopped">기다릴 까닭이 없는 글이 나와 끝냈다.</param>
    public sealed record Output(int ExitCode, string Text, bool IsStopped = false);

    private static readonly string[] Inherited =
    [
        "SystemRoot", "SystemDrive", "windir", "ComSpec", "PATH", "PATHEXT", "TEMP", "TMP", "USERNAME", "USERPROFILE",
        "HOMEDRIVE", "HOMEPATH", "APPDATA", "LOCALAPPDATA", "ProgramData", "ProgramFiles", "ProgramFiles(x86)",
        "ProgramW6432", "NUMBER_OF_PROCESSORS", "PROCESSOR_ARCHITECTURE",
    ];

    /// <summary>자식에게 넘길 환경 변수. 사용자가 걸어 둔 API 키나 CLI 폴더가 다른 로그인을 고르지 않게 필요한 것만 넘긴다.</summary>
    public static Dictionary<string, string> Environment(params (string Name, string Value)[] additions)
    {
        var values = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        foreach (var name in Inherited)
        {
            if (System.Environment.GetEnvironmentVariable(name) is { } value) values[name] = value;
        }
        foreach (var (name, value) in additions) values[name] = value;
        return values;
    }

    /// <summary>시간 안에 끝나지 않거나 그만두면 자식이 띄운 것까지 끝내고 null을 돌려준다.</summary>
    /// <param name="endsWithApp">앱이 끝나면 함께 끝낸다. 토큰을 갱신하는 명령은 도중에 끊으면 로그인이 풀리므로 쓰지 않는다.</param>
    /// <param name="stopsAt">표준 오류에 이 글이 나오면 기다리지 않고 끝낸다.</param>
    public static async Task<Output?> Run(
        string file, IEnumerable<string> arguments, IReadOnlyDictionary<string, string> environment, string directory,
        TimeSpan timeout, bool endsWithApp, CancellationToken cancel = default, string? stopsAt = null)
    {
        System.IO.Directory.CreateDirectory(directory);
        var start = new ProcessStartInfo(file)
        {
            WorkingDirectory = directory, UseShellExecute = false, CreateNoWindow = true, RedirectStandardInput = true,
            RedirectStandardOutput = true, RedirectStandardError = true, StandardOutputEncoding = Encoding.UTF8,
        };
        foreach (var argument in arguments) start.ArgumentList.Add(argument);
        start.Environment.Clear();
        foreach (var (name, value) in environment) start.Environment[name] = value;

        using var family = endsWithApp ? new ProcessFamily() : null;
        using var process = new Process { StartInfo = start };
        try
        {
            if (!process.Start()) return null;
        }
        catch (System.ComponentModel.Win32Exception)
        {
            return null;
        }
        family?.Add(process);
        process.StandardInput.Close();
        using var limit = CancellationTokenSource.CreateLinkedTokenSource(cancel);
        limit.CancelAfter(timeout);
        var output = process.StandardOutput.ReadToEndAsync(limit.Token);
        var errors = IsFound(stopsAt, process.StandardError, limit.Token);
        try
        {
            if (await errors)
            {
                process.Kill(entireProcessTree: true);
                return new Output(-1, "", IsStopped: true);
            }
            await process.WaitForExitAsync(limit.Token);
            return new Output(process.ExitCode, await output);
        }
        catch (OperationCanceledException)
        {
            process.Kill(entireProcessTree: true);
            return null;
        }
    }

    /// <summary>글이 나오면 바로 참이다. 끝까지 나오지 않으면 거짓이다.</summary>
    private static async Task<bool> IsFound(string? text, StreamReader reader, CancellationToken cancel)
    {
        var (read, buffer) = (new StringBuilder(), new char[4_096]);
        while (await reader.ReadAsync(buffer, cancel) is > 0 and var count)
        {
            if (text is null) continue;
            read.Append(buffer, 0, count);
            if (read.ToString().Contains(text, StringComparison.Ordinal)) return true;
        }
        return false;
    }

    /// <summary>알려진 설치 자리, 그다음 PATH에서 찾는다.</summary>
    public static string? Find(IEnumerable<string> known, params string[] names)
    {
        var search = (System.Environment.GetEnvironmentVariable("PATH") ?? "").Split(';', StringSplitOptions.RemoveEmptyEntries)
            .Select(folder => folder.Trim('"', ' ')).Where(Path.IsPathFullyQualified);
        return known.Concat(search.SelectMany(folder => names.Select(name => Path.Combine(folder, name))))
            .FirstOrDefault(File.Exists);
    }
}
