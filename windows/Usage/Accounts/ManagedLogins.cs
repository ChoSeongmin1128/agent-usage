namespace AgentUsage;

/// <summary>앱에서 하는 로그인. 공식 CLI가 앱의 폴더에 로그인하게 하고, 지울 때는 로그아웃한 뒤 휴지통으로 옮긴다.</summary>
/// <param name="recycle">폴더를 휴지통으로 옮긴다.</param>
public sealed class ManagedLogins(AppPaths paths, ClaudeCodeCommand claude, Action<string> recycle)
{
    /// <summary>로그인을 마치지 않은 폴더라는 표시. 도중에 앱이 끝나면 다음에 켤 때 정리한다.</summary>
    private const string Unfinished = ".agentusage-login";

    public bool HasClaudeCode => claude.IsInstalled;

    /// <summary>새 폴더에 로그인하고 그 폴더와 주인을 돌려준다. <see cref="Keep"/>을 부르기 전에는 계정 목록에 나오지 않는다. 하지 못하면 까닭이 담긴 <see cref="LoginException"/>을 던진다.</summary>
    public async Task<(string Folder, Owner Owner)> SignIn(Service service, LoginRun run)
    {
        var folder = Path.Combine(Root(service), Guid.NewGuid().ToString());
        try
        {
            Directory.CreateDirectory(folder);
            await File.WriteAllTextAsync(Path.Combine(folder, Unfinished), "");
            Check(await run(folder));
            if (OwnerIn(service, folder) is not { } owner || service == Service.Claude && !await claude.HasSubscription(folder)) throw new LoginException(Say("로그인한 계정을 확인하지 못했습니다.", "Couldn't verify the account you signed in to."));
            return (folder, owner);
        }
        catch (Exception)
        {
            Discard(folder);
            throw;
        }
    }

    /// <summary>끝까지 하지 못한 로그인을 알린다.</summary>
    internal static void Check(SignInOutcome outcome)
    {
        if (outcome.Kind == SignInOutcomeKind.Cancelled) throw new OperationCanceledException();
        if (outcome.Kind == SignInOutcomeKind.Failed) throw new LoginException(outcome.Message ?? Say("로그인을 마치지 못했습니다.", "Couldn't finish signing in."));
    }

    /// <summary>로그인을 마치지 않았거나 앱이 아직 확인하지 않은 폴더인지</summary>
    internal static bool IsUnfinished(string folder) => File.Exists(Path.Combine(folder, Unfinished));

    /// <summary>로그인한 폴더를 계속 쓰기로 했다.</summary>
    public static void Keep(string folder) => File.Delete(Path.Combine(folder, Unfinished));

    /// <summary>앱이 만든 로그인을 지운다. 하지 못하면 보여 줄 글을 돌려주고 로그인은 그대로 둔다.</summary>
    public async Task<string?> Remove(Service service, string folder)
    {
        if (!AppPaths.IsManaged(folder, Root(service))) return Say("이 앱이 만든 로그인이 아닙니다.", "This login wasn't created by this app.");
        if (service == Service.Claude && OwnerIn(service, folder) is not null)
        {
            try
            {
                if (!await claude.SignOut(folder)) return Say("Claude Code에서 로그아웃하지 못했습니다. 잠시 뒤 다시 시도하세요.", "Couldn't sign out of Claude Code. Try again in a moment.");
            }
            catch (ProblemException)
            {
                return Say("로그아웃하려면 이 PC에 Claude Code가 필요합니다.", "Claude Code must be installed on this PC to sign out.");
            }
        }
        return Discard(folder) ? null : Say("로그인 폴더를 휴지통으로 옮기지 못했습니다. 다시 시도하세요.", "Couldn't move the login folder to the Recycle Bin. Try again.");
    }

    /// <summary>앱이 끝나 마치지 못한 로그인을 정리한다.</summary>
    public void CleanUp()
    {
        foreach (var root in new[] { paths.ClaudeAccounts, paths.CodexAccounts }.Where(Directory.Exists))
        {
            foreach (var folder in Directory.EnumerateDirectories(root).Where(folder => AppPaths.IsManaged(folder, root) && IsUnfinished(folder)).ToList())
                Discard(folder);
        }
    }

    private bool Discard(string folder)
    {
        try
        {
            recycle(folder);
            return !Directory.Exists(folder);
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException or OperationCanceledException)
        {
            return false;
        }
    }

    private string Root(Service service) => service == Service.Claude ? paths.ClaudeAccounts : paths.CodexAccounts;

    private static Owner? OwnerIn(Service service, string folder) => service == Service.Claude ? ClaudeCodeLogin.In(folder).Owner() : CodexLogin.Owner(folder);
}

/// <summary>공식 CLI가 이 폴더에 로그인하게 하고 끝날 때까지 기다린다. null이면 CLI의 기본 자리다.</summary>
public delegate Task<SignInOutcome> LoginRun(string? folder);

/// <param name="message">화면에 그대로 보일 까닭</param>
public sealed class LoginException(string message) : Exception(message);
