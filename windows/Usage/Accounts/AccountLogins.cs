namespace AgentUsage;

public enum LoginStep
{
    /// <summary>로그인하는 방법을 고른다.</summary>
    Choosing,
    Starting, Installing, Waiting, Checking, Failed,
}

/// <summary>계정 표의 한 줄에서 하는 로그인</summary>
/// <param name="Account">다시 로그인하는 계정. 새 계정이면 null이다.</param>
/// <param name="Ways">이 줄에서 고를 수 있는 방법</param>
/// <param name="IsOpen">브라우저가 열렸는지</param>
/// <param name="ShowsCode">앱이 가진 링크의 페이지가 코드를 보여 주는지</param>
/// <param name="NeedsCode">사용자가 그 링크를 써서 코드를 넣어야 하는지. CLI가 연 페이지는 저절로 끝난다.</param>
public sealed record LoginLine(
    string Id, Service Service, Account? Account, IReadOnlyList<LoginWay> Ways, LoginStep Step, Uri? Link = null,
    bool IsOpen = false, bool ShowsCode = false, bool NeedsCode = false, string? Problem = null)
{
    public bool IsRunning => Step is not (LoginStep.Choosing or LoginStep.Failed);
}

public enum LoginEndingKind { SignedIn, Cancelled, Failed }

/// <summary>로그인 한 번이 끝난 모습. 화면의 줄은 다음 로그인이 덮을 수 있어 시도마다 따로 돌려준다.</summary>
/// <param name="Text">로그인한 계정의 이름이나 하지 못한 까닭</param>
public sealed record LoginEnding(LoginEndingKind Kind, string Text = "");

/// <summary>로그인을 시작한 모습</summary>
/// <param name="Line">줄에서 하는 로그인. 고를 것 없이 다른 창을 열었으면 null이다.</param>
/// <param name="Ending">공식 CLI로 하는 로그인의 끝. 방법을 고르게 했으면 null이다.</param>
public sealed record LoginStart(LoginLine? Line, Task<LoginEnding>? Ending = null);

/// <summary>계정 목록의 줄 안에서 하는 로그인. 서비스마다 하나씩 하고, 설정 창을 닫아도 이어진다. 화면 스레드에서만 부른다.</summary>
public sealed class AccountLogins(AccountManager accounts, UsageCore core, Action<Uri> open, Action<string> copy)
{
    private readonly Dictionary<Service, LoginLine> lines = [];
    private readonly Dictionary<string, Attempt> running = [];

    private sealed record Attempt(CancellationTokenSource Cancellation, Task<LoginEnding> Ending)
    {
        /// <summary>공식 CLI가 돌고 있는지. 앱이 계정을 확인하는 동안에는 거짓이다.</summary>
        internal bool IsInCommand { get; set; }
    }

    public IReadOnlyDictionary<Service, LoginLine> Lines => lines;

    /// <summary>방금 로그인한 계정. 다음 로그인을 시작하거나 설정 창을 닫으면 지운다.</summary>
    public IReadOnlySet<string> Added { get; private set; } = new HashSet<string>();

    public bool IsRunning => lines.Values.Any(line => line.IsRunning);

    public event Action? Changed;
    /// <summary>CLI가 아닌 방법을 골랐을 때</summary>
    public event Action<LoginWay, Service, Account?>? OtherChosen;

    /// <summary>앞서 하던 같은 서비스의 로그인은 그만둔다.</summary>
    /// <param name="account">다시 로그인하는 계정. 새 계정이면 null이다.</param>
    public LoginStart Start(Service service, Account? account = null)
    {
        if (lines.GetValueOrDefault(service) is { IsRunning: true } current && current.Account?.Id == account?.Id && running.TryGetValue(current.Id, out var now))
            return new(current, now.Ending);
        var ways = accounts.Ways(service, account);
        Drop(service);
        Added = new HashSet<string>();
        if (ways is [not LoginWay.Cli])
        {
            OtherChosen?.Invoke(ways[0], service, account);
            Changed?.Invoke();
            return new(null);
        }
        var line = new LoginLine(Guid.NewGuid().ToString(), service, account, ways, ways[0] == LoginWay.Cli ? LoginStep.Starting : LoginStep.Choosing);
        lines[service] = line;
        if (line.IsRunning)
        {
            var cancellation = new CancellationTokenSource();
            running[line.Id] = new(cancellation, Run(line, cancellation.Token));
        }
        Changed?.Invoke();
        return new(line, running.GetValueOrDefault(line.Id)?.Ending);
    }

    private async Task<LoginEnding> Run(LoginLine line, CancellationToken cancellation)
    {
        // 부른 쪽이 running에 담은 뒤에 시작한다.
        await Task.Yield();
        var before = accounts.Entries.Select(entry => entry.Account.Id).ToHashSet();
        LoginEnding ending;
        string? added = null;
        try
        {
            var confirmed = await accounts.SignIn(line.Service, line.Account, folder => RunCommand(line, folder, cancellation), cancellation);
            var entries = accounts.Entries.Where(entry => entry.Account.Service == line.Service).Select(entry => entry.Account).ToList();
            // 다시 로그인하면서 다른 계정으로 로그인했으면 그 계정이 새로 나온다.
            var account = entries.FirstOrDefault(account => account.Id == confirmed) ?? entries.FirstOrDefault(account => !before.Contains(account.Id))
                ?? entries.FirstOrDefault(account => account.Id == line.Account?.Id);
            added = account?.Id;
            ending = new(LoginEndingKind.SignedIn, account?.Name ?? line.Service.DisplayName());
        }
        catch (LoginException exception)
        {
            ending = new(LoginEndingKind.Failed, exception.Message);
        }
        catch (OperationCanceledException)
        {
            ending = new(LoginEndingKind.Cancelled);
        }
        catch (Exception exception)
        {
            // 폴더를 만들지 못했거나 그사이 CLI가 사라졌다. 줄이 멈춘 채로 남으면 다시 할 수 없다.
            _ = core.Log(Say("로그인", "Sign In"), Say($"예상하지 못한 오류: {exception.GetType().Name}", $"unexpected error: {exception.GetType().Name}"));
            ending = new(LoginEndingKind.Failed, Say("로그인을 마치지 못했습니다.", "Couldn't finish signing in."));
        }
        running.Remove(line.Id);
        if (lines.GetValueOrDefault(line.Service)?.Id != line.Id) return ending;
        if (ending.Kind == LoginEndingKind.Failed) lines[line.Service] = line with { Step = LoginStep.Failed, Problem = ending.Text };
        else lines.Remove(line.Service);
        if (added is not null) Added = new HashSet<string> { added };
        Changed?.Invoke();
        return ending;
    }

    private async Task<SignInOutcome> RunCommand(LoginLine line, string? folder, CancellationToken cancellation)
    {
        if (cancellation.IsCancellationRequested || !running.TryGetValue(line.Id, out var attempt)) return new(SignInOutcomeKind.Cancelled);
        attempt.IsInCommand = true;
        try
        {
            return await core.SignIn(line.Id, line.Service, folder, stage => Take(line, stage));
        }
        finally
        {
            attempt.IsInCommand = false;
        }
    }

    private void Take(LoginLine line, SignInStage stage)
    {
        if (lines.GetValueOrDefault(line.Service) is not { } current || current.Id != line.Id) return;
        var step = stage.Kind switch
        {
            SignInStageKind.Starting => LoginStep.Starting,
            SignInStageKind.Installing => LoginStep.Installing,
            SignInStageKind.Checking => LoginStep.Checking,
            _ => LoginStep.Waiting,
        };
        lines[line.Service] = current with
        {
            Step = step, Link = stage.Link is { } link ? new Uri(link) : null, IsOpen = stage.IsOpen, ShowsCode = stage.ShowsCode,
            NeedsCode = stage.ShowsCode && !stage.IsOpen,
        };
        Changed?.Invoke();
    }

    public void OpenBrowser(Service service) => UseLink(service, open);

    /// <summary>다른 브라우저나 프로필에서 열 수 있게 한다.</summary>
    public void CopyLink(Service service) => UseLink(service, link => copy(link.AbsoluteUri));

    private void UseLink(Service service, Action<Uri> use)
    {
        if (lines.GetValueOrDefault(service) is not { Step: LoginStep.Waiting, Link: { } link } line) return;
        use(link);
        lines[service] = line with { IsOpen = true, NeedsCode = line.ShowsCode };
        Changed?.Invoke();
    }

    public void Send(Service service, string code)
    {
        if (lines.GetValueOrDefault(service) is { } line && code.Trim() is { Length: > 0 } text) _ = core.SendSignInCode(line.Id, text);
    }

    public void Choose(Service service, LoginWay way)
    {
        var account = lines.GetValueOrDefault(service)?.Account;
        Drop(service);
        if (way == LoginWay.Cli) Start(service, account); else OtherChosen?.Invoke(way, service, account);
        Changed?.Invoke();
    }

    /// <summary>하던 로그인을 그만두고 방법을 고르게 한다.</summary>
    public void ShowWays(Service service)
    {
        if (lines.GetValueOrDefault(service) is not { } line) return;
        Drop(service);
        lines[service] = new LoginLine(Guid.NewGuid().ToString(), service, line.Account, line.Ways, LoginStep.Choosing);
        Changed?.Invoke();
    }

    public void Retry(Service service)
    {
        var account = lines.GetValueOrDefault(service)?.Account;
        Drop(service);
        Start(service, account);
    }

    public void Cancel(Service service)
    {
        Drop(service);
        Changed?.Invoke();
    }

    public void ForgetAdded() => Added = new HashSet<string>();

    /// <summary>앱을 끝낼 때 로그인 명령까지 끝나기를 기다린다.</summary>
    public async Task Stop()
    {
        lines.Clear();
        var attempts = running.ToList();
        foreach (var (id, attempt) in attempts) Stop(id, attempt);
        await Task.WhenAll(attempts.Select(attempt => attempt.Value.Ending));
    }

    private void Drop(Service service)
    {
        if (lines.Remove(service, out var line) && running.TryGetValue(line.Id, out var attempt)) Stop(line.Id, attempt);
    }

    /// <summary>공식 CLI가 끝나 계정을 확인하는 중이면 저장하지 않게만 한다.</summary>
    private void Stop(string id, Attempt attempt)
    {
        attempt.Cancellation.Cancel();
        if (attempt.IsInCommand) _ = core.CancelSignIn(id);
    }
}
