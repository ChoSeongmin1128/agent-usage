namespace AgentUsage;

/// <summary>
/// 계정마다 물을 때가 되면 묻고, 앱과 명령줄이 함께 쓰는 기록을 화면에 옮긴다.
/// 만든 스레드(화면 스레드)에서만 부른다.
/// </summary>
public sealed class UsageMonitor : IDisposable
{
    private readonly UsageCore core;
    private readonly ActivityMonitor activity;
    private readonly SynchronizationContext context = SynchronizationContext.Current
        ?? throw new InvalidOperationException(Say("화면 스레드에서 만들어야 합니다.", "must be created on the UI thread"));
    private readonly CancellationTokenSource stopping = new();
    private readonly FileSystemWatcher record;
    /// <summary>묻고 있는 계정과 그 요청. 겹쳐 물었으면 여럿이고, 먼저 물은 것이 나중에 끝날 수도 있다.</summary>
    private readonly Dictionary<string, List<Access>> running = [];
    private readonly Dictionary<string, DateTimeOffset> askedAt = [];
    private readonly Dictionary<string, DateTimeOffset> announcedAt = [];
    private HashSet<string> paused = [];
    private CancellationTokenSource scheduling = new();
    private bool isPopoverOpen;
    private DateTimeOffset? popoverOpenedAt;
    private bool isReloadPending;

    public UsageMonitor(UsageCore core, ActivityMonitor activity)
    {
        (this.core, this.activity) = (core, activity);
        Directory.CreateDirectory(core.Directory);
        record = new FileSystemWatcher(core.Directory, "ledger.json");
        record.Changed += (_, _) => Post(RecordChanged);
        record.Created += (_, _) => Post(RecordChanged);
        record.Renamed += (_, _) => Post(RecordChanged);
        activity.Started += () => Post(Reschedule);
    }

    /// <summary>작업 표시줄, 팝오버, 명령줄에 보일 계정</summary>
    public IReadOnlyList<Account> Accounts { get; private set; } = [];
    public Contents Contents { get; private set; } = Contents.Empty;
    public IReadOnlyDictionary<string, NextCheck> NextChecks { get; private set; } = new Dictionary<string, NextCheck>();
    public IReadOnlyCollection<string> Checking => running.Keys;

    /// <summary>화면에 나올 것이 바뀌었을 때</summary>
    public event Action? Changed;
    /// <summary>새 값이 들어왔을 때. 명령줄이 읽은 값도 온다.</summary>
    public event Action<Account, Reading>? Read;
    /// <summary>로그인의 주인이 바뀌었을 때</summary>
    public event Action? OwnerChanged;
    /// <summary>자동 조회 직전. 그사이 바뀐 로그인을 찾는다.</summary>
    public Func<Task>? BeforeCheck { get; set; }

    /// <summary>조회하지 않는 계정의 지난 값</summary>
    public IReadOnlyList<AccountRow> Rows(IReadOnlyList<Account> hidden, ScreenStyle style) => hidden.Count == 0 ? []
        : [.. UsageRules.Rows(new Situation(hidden, Contents.Records, new Dictionary<string, string>(), new Dictionary<string, NextCheck>(), []), style, DateTimeOffset.UtcNow).Select(row => row with { IsInMenuBar = false })];

    public IReadOnlyList<AccountRow> Rows(ScreenStyle style) =>
        UsageRules.Rows(new Situation(Accounts, Contents.Records, Contents.MenuBar, NextChecks, [.. Checking]), style, DateTimeOffset.UtcNow);

    public async Task Start()
    {
        record.EnableRaisingEvents = true;
        await Reload();
        _ = Tick();
    }

    /// <summary>분이 바뀌면 남은 시간도 바뀐다. 잠든 동안 밀린 조회가 있으면 바로 다시 정한다.</summary>
    private async Task Tick()
    {
        using var clock = new PeriodicTimer(TimeSpan.FromSeconds(30));
        while (await clock.WaitForNextTickAsync(stopping.Token).AsTask().ContinueWith(tick => tick.IsCompletedSuccessfully && tick.Result))
        {
            if (stopping.IsCancellationRequested) return;
            Changed?.Invoke();
            if (NextChecks.Values.Any(next => next.At <= DateTimeOffset.UtcNow)) Reschedule();
        }
    }

    public void Show(IReadOnlyList<Account> accounts)
    {
        Accounts = accounts;
        AnnounceReadings();
        Changed?.Invoke();
        Reschedule();
    }

    public void PopoverChanged(bool isOpen)
    {
        isPopoverOpen = isOpen;
        if (isOpen) popoverOpenedAt = DateTimeOffset.UtcNow;
        Reschedule();
    }

    /// <summary>사용자가 시킨 새로고침. 방금 읽은 계정은 묻지 않고 그 값을 그대로 둔다.</summary>
    public Task Refresh(IReadOnlyList<Account>? accounts = null, Access access = Access.Refresh) => Check(accounts ?? Accounts, access);

    public async Task SelectForBar(Account account)
    {
        Contents = Contents with { MenuBar = new Dictionary<string, string>(Contents.MenuBar) { [account.Service.Key()] = account.Id } };
        Changed?.Invoke();
        await core.SelectMenuBarAccount(account.Service, account.Id);
        await Reload();
    }

    /// <summary>사용자가 지운 계정. 조회가 끝난 뒤에 부른다.</summary>
    public async Task Forget(string id)
    {
        askedAt.Remove(id);
        announcedAt.Remove(id);
        await core.Forget(id);
        await Reload();
    }

    /// <summary>로그인의 자리를 바꾸는 동안 이 계정을 묻지 않는다.</summary>
    public void Pause(IEnumerable<string> accounts)
    {
        paused = [.. accounts];
        Reschedule();
    }

    private async Task Check(IReadOnlyList<Account> accounts, Access access)
    {
        if (stopping.IsCancellationRequested) return;
        // 묻고 있는 조회가 할 수 없는 일이면 겹쳐 묻는다. 차례와 한꺼번에 묻는 수는 Rust가 지킨다.
        var asked = accounts.Where(account => !paused.Contains(account.Id) && (!running.TryGetValue(account.Id, out var now) || now.Max() < access)).ToList();
        if (asked.Count == 0) return;
        foreach (var account in asked)
        {
            if (running.TryGetValue(account.Id, out var others)) others.Add(access); else running[account.Id] = [access];
            askedAt[account.Id] = DateTimeOffset.UtcNow;
        }
        Changed?.Invoke();
        await Task.WhenAll(asked.Select(account => Ask(account, access)));
        await Reload();
    }

    private async Task Ask(Account account, Access access)
    {
        var answer = await core.Ask(account, access);
        running[account.Id].Remove(access);
        if (running[account.Id].Count == 0) running.Remove(account.Id);
        if (answer is null || stopping.IsCancellationRequested) return;
        Contents = Contents with { Records = new Dictionary<string, UsageRecord>(Contents.Records) { [answer.Account.Id] = answer.Record } };
        AnnounceReadings();
        Changed?.Invoke();
        if (answer.Outcome.Problem == Problem.AccountChanged) OwnerChanged?.Invoke();
    }

    /// <summary>명령줄이 바꾼 기록도 여기로 들어온다.</summary>
    public async Task Reload()
    {
        var latest = await core.Contents();
        if (stopping.IsCancellationRequested) return;
        Contents = latest;
        AnnounceReadings();
        Changed?.Invoke();
        Reschedule();
    }

    /// <summary>짧은 사이의 변경은 한 번으로 모은다.</summary>
    private async void RecordChanged()
    {
        if (isReloadPending) return;
        isReloadPending = true;
        await Task.Delay(300);
        isReloadPending = false;
        if (!stopping.IsCancellationRequested) await Reload();
    }

    private void AnnounceReadings()
    {
        foreach (var account in Accounts)
        {
            if (Contents.Records.GetValueOrDefault(account.Id)?.Reading is not { } reading) continue;
            if (announcedAt.TryGetValue(account.Id, out var last) && reading.FetchedAt <= last) continue;
            announcedAt[account.Id] = reading.FetchedAt;
            Read?.Invoke(account, reading);
        }
    }

    /// <summary>언제 물을지는 Rust가 정한다. 앱은 사용자가 쓰는 모습을 알려 주고 그 시각에 맞춰 깨어난다.</summary>
    private async void Reschedule()
    {
        if (stopping.IsCancellationRequested) return;
        activity.WatchNewFolders();
        scheduling.Cancel();
        scheduling.Dispose();
        scheduling = CancellationTokenSource.CreateLinkedTokenSource(stopping.Token);
        // 다시 정하면 앞의 것은 치우므로 토큰만 들고 있는다.
        var turn = scheduling.Token;
        var attention = new Attention(
            isPopoverOpen, popoverOpenedAt, activity.ActiveAt, new Dictionary<string, DateTimeOffset>(askedAt), [.. running.Keys.Union(paused)]);
        var plan = await core.NextChecks(Accounts, attention);
        // 묻는 사이에 다시 정하기 시작했으면 그쪽을 따른다.
        if (turn.IsCancellationRequested) return;
        NextChecks = plan.Checks;
        Changed?.Invoke();
        if (plan.WakeAt is not { } next) return;
        var wait = next - DateTimeOffset.UtcNow;
        try
        {
            await Task.Delay(wait > TimeSpan.Zero ? wait : TimeSpan.Zero, turn);
        }
        catch (OperationCanceledException)
        {
            return;
        }
        await CheckDue();
    }

    private async Task CheckDue()
    {
        if (BeforeCheck is { } prepare) await prepare();
        var limit = DateTimeOffset.UtcNow.AddSeconds(1);
        var ready = Accounts.Where(account =>
            !running.ContainsKey(account.Id) && !paused.Contains(account.Id) && (!NextChecks.TryGetValue(account.Id, out var next) || next.At <= limit)).ToList();
        if (ready.Count == 0) Reschedule(); else await Check(ready, Access.Refresh);
    }

    private void Post(Action action) => context.Post(_ => action(), null);

    public void Dispose()
    {
        stopping.Cancel();
        scheduling.Dispose();
        record.Dispose();
        activity.Dispose();
    }
}
