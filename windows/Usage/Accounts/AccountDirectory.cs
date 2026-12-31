namespace AgentUsage;

public static class Services
{
    public static readonly IReadOnlyList<Service> All = [Service.Claude, Service.Codex, Service.Antigravity];

    public static string Key(this Service service) => service switch
    {
        Service.Claude => "claude",
        Service.Codex => "codex",
        _ => "antigravity",
    };

    public static string DisplayName(this Service service) => service.ToString();
}

/// <summary>이 PC에서 찾은 계정 목록. 앱과 명령줄이 함께 쓰며, 설정은 읽기만 한다.</summary>
public sealed class AccountDirectory(AppPaths paths, Antigravity antigravity)
{
    private readonly AccountPreferenceStore preferences = new(paths.AccountPreferences);

    /// <summary>사용자가 정한 순서. 숨긴 계정도 들어 있다.</summary>
    public AccountListing List()
    {
        var chosen = preferences.Current;
        var found = Services.All.ToDictionary(
            service => service.Key(), service => Find(service, chosen.Folders.GetValueOrDefault(service.Key(), [])));
        return UsageRules.Accounts(found, chosen.Settings);
    }

    private IReadOnlyList<Found> Find(Service service, IReadOnlyList<string> added) => service switch
    {
        Service.Claude =>
            [
                .. Find(ClaudeCodeLogin.Default(paths.Home).Folder, paths.ClaudeAccounts, ".claude", added, login =>
                    (login.Kind == LoginKind.Default ? ClaudeCodeLogin.Default(paths.Home) : ClaudeCodeLogin.In(login.Reference)).Owner()),
                .. new WebLogins(paths.WebLogins).All.SelectMany(login =>
                    login.Organizations.Select(owner => new Found(new Login(LoginKind.Web, login.Id), owner))),
            ],
        Service.Codex =>
            Find(Path.Combine(paths.Home, ".codex"), paths.CodexAccounts, ".codex", added, login => CodexLogin.Owner(login.Reference)),
        _ => antigravity.Executable is not null ? [new Found(new Login(LoginKind.Default, "agy"), new Owner())] : [],
    };

    /// <summary>기본 로그인, 앱이 만든 폴더, 기본 폴더 옆에 둔 폴더, 사용자가 추가한 폴더에서 로그인이 있는 것</summary>
    private IReadOnlyList<Found> Find(
        string standard, string managedRoot, string siblingName, IReadOnlyList<string> added, Func<Login, Owner?> owner)
    {
        var managed = Directory.Exists(managedRoot)
            ? Directory.EnumerateDirectories(managedRoot).Where(path => AppPaths.IsManaged(path, managedRoot) && !ManagedLogins.IsUnfinished(path)).Order()
            : Enumerable.Empty<string>();
        var others = paths.Siblings(siblingName).Concat(added).Select(path => new Login(LoginKind.Folder, path));
        return
        [
            .. from login in managed.Select(path => new Login(LoginKind.Managed, path))
                   .Prepend(new Login(LoginKind.Default, standard)).Concat(others)
                   .DistinctBy(login => login.Reference, FolderPath.Comparer)
               let found = owner(login)
               where found is not null
               select new Found(login, found),
        ];
    }
}
