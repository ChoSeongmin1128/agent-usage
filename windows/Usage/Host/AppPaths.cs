namespace AgentUsage;

/// <summary>앱이 쓰는 폴더. 사용자 프로필 안이라 다른 사용자가 읽지 못한다.</summary>
public sealed record AppPaths(string Home, string Data)
{
#if STAGING
    public const string AppName = "AgentUsage-stg";
#else
    public const string AppName = "AgentUsage";
#endif

    public static readonly AppPaths Current = new(
        Environment.GetFolderPath(Environment.SpecialFolder.UserProfile),
        Path.Combine(Local, AppName));

    /// <summary>
    /// 패키지로 설치한 앱이 AppData에 새로 만드는 폴더는 이 앱에만 보이는 곳으로 옮겨진다.
    /// 로그인 폴더는 공식 CLI도 열어야 하므로 옮겨지지 않는 패키지 폴더를 쓴다.
    /// </summary>
    private static string Local => AppPackage.IsPresent
        ? Windows.Storage.ApplicationData.Current.LocalFolder.Path
        : Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);

    public string Usage => Path.Combine(Data, "usage");
    public string AccountPreferences => Path.Combine(Data, "accounts.json");
    public string Preferences => Path.Combine(Data, "preferences.json");
    /// <summary>떼어 낸 창의 자리처럼 앱이 저절로 기억하는 것</summary>
    public string WindowState => Path.Combine(Data, "window.json");
    /// <summary>예상하지 못한 오류의 기록. 마지막 것만 남긴다.</summary>
    public string ErrorReport => Path.Combine(Data, "error.txt");
    /// <summary>끝나지 않은 기본 로그인 전환의 기록</summary>
    public string SwitchRecord => Path.Combine(Data, "switch.dat");
    public string AlertMemory => Path.Combine(Data, "alerts.json");
    public string WebLogins => Path.Combine(Data, "web-logins.json");
    /// <summary>WebView2가 쓰는 폴더. 로그인은 남기지 않는다.</summary>
    public string WebView => Path.Combine(Data, "webview");
    public string ClaudeAccounts => Path.Combine(Data, "claude-accounts");
    public string CodexAccounts => Path.Combine(Data, "codex-accounts");

    /// <summary>외부 명령을 실행하는 빈 폴더. 실행한 곳에 프로젝트 기록이 생기므로 사용자 폴더를 피한다.</summary>
    public string CommandWork => Path.Combine(Data, "command-work");

    /// <summary>홈에 둔 폴더 가운데 이름이 이렇게 시작하는 것. 예: .claude-회사, .codex_work</summary>
    public IEnumerable<string> Siblings(string name)
    {
        if (!Directory.Exists(Home)) return [];
        return new DirectoryInfo(Home).EnumerateDirectories(name + "*")
            .Where(folder => folder.Name.Length > name.Length && folder.Name[name.Length] is '-' or '_')
            .Select(folder => folder.FullName).Order(StringComparer.OrdinalIgnoreCase);
    }

    /// <summary>앱이 만든 로그인 폴더인지. 이름만 본다.</summary>
    public static bool IsManaged(string path, string root) =>
        Guid.TryParseExact(Path.GetFileName(path), "D", out _)
        && string.Equals(Path.GetDirectoryName(path), root, StringComparison.OrdinalIgnoreCase);
}

/// <summary>윈도우는 같은 폴더를 대소문자와 구분 기호만 다르게 적을 수 있다.</summary>
public static class FolderPath
{
    public static readonly StringComparer Comparer = StringComparer.OrdinalIgnoreCase;

    /// <summary>조회 기록은 폴더를 글자로 구분하므로 디스크에 적힌 표기 하나로 맞춘다.</summary>
    public static string Normalize(string path)
    {
        var full = Path.TrimEndingDirectorySeparator(Path.GetFullPath(path));
        if (Path.GetDirectoryName(full) is not { } parent) return full.ToUpperInvariant();
        var name = Path.GetFileName(full);
        try
        {
            name = new DirectoryInfo(parent).EnumerateFileSystemInfos(name).FirstOrDefault()?.Name ?? name;
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException)
        {
        }
        return Path.Combine(Normalize(parent), name);
    }
}
