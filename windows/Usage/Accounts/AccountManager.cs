namespace AgentUsage;

/// <summary>로그인하는 방법</summary>
public enum LoginWay
{
    /// <summary>공식 CLI와 사용자의 브라우저</summary>
    Cli,
    Web,
    SessionKey,
    /// <summary>다른 로그인이 든 CLI 폴더를 고른다.</summary>
    Folder,
}

/// <summary>이 PC에서 찾은 계정 목록. 바뀐 목록은 <see cref="UsageMonitor"/>에 넘긴다. 화면 스레드에서만 부른다.</summary>
public sealed class AccountManager(AppPaths paths, AccountDirectory directory, UsageCore core, UsageMonitor monitor, ManagedLogins logins)
{
    private readonly AccountPreferenceStore preferences = new(paths.AccountPreferences);
    private readonly WebLogins web = new(paths.WebLogins);
    private Task? search;
    private bool needsAnotherSearch;
    /// <summary>로그인마다 조직을 마지막으로 확인한 때</summary>
    private readonly Dictionary<string, DateTimeOffset> organizationsFoundAt = [];

    /// <summary>숨긴 계정까지, 사용자가 정한 순서</summary>
    public IReadOnlyList<AccountEntry> Entries { get; private set; } = [];

    /// <summary>찾은 로그인이 하나도 없는 서비스</summary>
    public IReadOnlyList<MissingService> Missing { get; private set; } = [];

    /// <summary>기본 로그인으로 바꾸고 있는 계정</summary>
    public string? Switching { get; private set; }

    private static readonly string ChangedMeanwhile = Say("그사이 로그인이 바뀌었습니다. 목록에서 다시 확인하세요.", "The login changed meanwhile. Check the list again.");

    public event Action? Changed;
    /// <summary>앱이 바꾼 기본 로그인을 다른 프로그램이 되돌렸을 때</summary>
    public event Action<string>? Reverted;

    /// <summary>찾는 중에 다시 부르면 끝난 뒤 한 번 더 찾는다. 늦게 끝난 결과가 새 결과를 덮지 않는다.</summary>
    public Task Find()
    {
        needsAnotherSearch = true;
        return search ??= Search();
    }

    private async Task Search()
    {
        // 부른 쪽이 search에 담은 뒤에 시작한다.
        await Task.Yield();
        try
        {
            while (needsAnotherSearch)
            {
                needsAnotherSearch = false;
                var listing = await Task.Run(directory.List);
                // 찾는 사이에 사용자가 바꾼 이름, 숨김, 순서를 옛 결과로 덮지 않는다.
                if (!needsAnotherSearch) Take(listing);
            }
        }
        finally
        {
            search = null;
        }
    }

    private void Take(AccountListing listing)
    {
        preferences.Change(current => current with { Settings = listing.Settings });
        (Entries, Missing) = (listing.Entries, listing.Missing);
        // 주인을 모를 때는 찾은 자리로 계정을 가렸다. 주인을 알게 되면 작업 표시줄에 고른 것도 따라간다.
        foreach (var service in Services.All)
        {
            if (monitor.Contents.MenuBar.GetValueOrDefault(service.Key()) is not { } chosen) continue;
            if (listing.Renamed.GetValueOrDefault(chosen) is { } id && Entries.FirstOrDefault(entry => entry.Account.Id == id) is { } entry)
                _ = monitor.SelectForBar(entry.Account);
        }
        foreach (var message in listing.Reverted) Reverted?.Invoke(message);
        monitor.Show([.. Entries.Where(entry => entry.IsShown).Select(entry => entry.Account)]);
        Changed?.Invoke();
    }

    /// <summary>터미널에서 하던 로그인이 끝났을 때 부른다. 화면을 다시 열지 않아도 새 값이 나온다.</summary>
    public async Task SignedIn()
    {
        await Find();
        await monitor.Refresh(access: Access.SignedIn);
    }

    public Task Show(Account account, bool isShown) => Show(account.Id, isShown);

    /// <summary>로그인이 없는 서비스를 팝오버에서 숨긴다. 설정의 계정 화면에는 남는다.</summary>
    public Task Hide(Service service) => Show(service.Key(), false);

    private Task Show(string id, bool isShown) => Change(settings => settings with
    {
        Hidden = isShown ? [.. settings.Hidden.Where(hidden => hidden != id)] : [.. settings.Hidden.Append(id).Distinct()],
    });

    public string Alias(Account account) => preferences.Current.Settings.Aliases.GetValueOrDefault(account.Id, "");

    /// <summary>비우면 이메일을 이름으로 쓴다.</summary>
    public Task Rename(Account account, string name)
    {
        name = name.Trim();
        return Change(settings =>
        {
            var aliases = new Dictionary<string, string>(settings.Aliases);
            if (name.Length == 0) aliases.Remove(account.Id); else aliases[account.Id] = name;
            return settings with { Aliases = aliases };
        });
    }

    /// <summary>같은 서비스 안에서 이 자리로 옮긴다. 작업 표시줄과 팝오버도 이 순서를 쓴다.</summary>
    public Task Move(string id, int place)
    {
        if (Entries.FirstOrDefault(entry => entry.Account.Id == id)?.Account.Service is not { } service) return Task.CompletedTask;
        var ids = Entries.Where(entry => entry.Account.Service == service).Select(entry => entry.Account.Id).ToList();
        ids.Remove(id);
        ids.Insert(Math.Clamp(place, 0, ids.Count), id);
        return Change(settings => UsageRules.Arrange(settings, service, ids));
    }

    /// <summary>사용자가 고른 CLI 폴더. 이미 있거나 로그인이 없으면 목록이 그대로다.</summary>
    public Task AddFolder(Service service, string folder)
    {
        folder = FolderPath.Normalize(folder);
        preferences.Change(current =>
        {
            var folders = current.Folders.GetValueOrDefault(service.Key(), []);
            return folders.Contains(folder, FolderPath.Comparer) ? current : current with
            {
                Folders = new Dictionary<string, IReadOnlyList<string>>(current.Folders) { [service.Key()] = [.. folders, folder] },
            };
        });
        return Find();
    }

    // 로그인하기와 지우기

    /// <summary>로그인하는 방법. 권하는 순서다. 새 계정이면 account가 null이다.</summary>
    public IReadOnlyList<LoginWay> Ways(Service service, Account? account)
    {
        if (service == Service.Antigravity) return [LoginWay.Cli];
        if (service == Service.Codex) return account is null ? [LoginWay.Cli, LoginWay.Folder] : [LoginWay.Cli];
        // Claude Code를 쓰지 않는 사람은 웹 로그인으로만 연결할 수 있다.
        if (account is null) return [.. logins.HasClaudeCode ? new[] { LoginWay.Cli } : [], LoginWay.Web, LoginWay.SessionKey, LoginWay.Folder];
        return logins.HasClaudeCode && account.Logins.Any(login => login.Kind != LoginKind.Web) ? [LoginWay.Cli] : [LoginWay.Web];
    }

    /// <summary>공식 CLI로 로그인하고 목록에 넣는다. 하지 못하면 까닭이 담긴 <see cref="LoginException"/>을 던진다.</summary>
    /// <param name="expected">다시 로그인하는 계정. 새 계정이면 null이다.</param>
    /// <param name="cancellation">CLI가 끝난 뒤 계정을 확인하는 동안 취소하면 저장하지 않는다.</param>
    /// <returns>앱이 확인한 계정의 식별자. 사용자의 자리에 로그인했으면 확인하지 않아 null이다.</returns>
    public async Task<string?> SignIn(Service service, Account? expected, LoginRun run, CancellationToken cancellation = default)
    {
        // 사용자가 만든 로그인은 그 자리에 다시 로그인해 터미널에서도 풀리게 한다.
        if (expected is not null && expected.Logins.All(login => login.Kind != LoginKind.Managed))
        {
            var isDefault = expected.Logins.Any(login => login.Kind == LoginKind.Default);
            ManagedLogins.Check(await run(isDefault ? null : expected.Logins.FirstOrDefault(login => login.Kind == LoginKind.Folder)?.Reference));
            await SignedIn();
            return null;
        }
        if (service == Service.Antigravity)
        {
            ManagedLogins.Check(await run(null));
            await SignedIn();
            return null;
        }
        var (folder, owner) = await logins.SignIn(service, run);
        // 식별자와 이름을 정하는 규칙은 목록과 같다.
        var found = UsageRules.Accounts(
            new Dictionary<string, IReadOnlyList<Found>> { [service.Key()] = [new(new(LoginKind.Managed, folder), owner)] }, preferences.Current.Settings).Entries.Single().Account;
        var refusal = UsageRules.Accept(new([owner], expected)
        {
            Shown = [.. Entries.Where(entry => entry.IsShown && entry.Account.Service == service).Select(entry => entry.Account)],
            Problems = monitor.Contents.Records.Where(record => record.Value.Problem is not null).ToDictionary(record => record.Key, record => record.Value.Problem!.Value),
        }).Refusal;
        if (refusal is not null || cancellation.IsCancellationRequested)
        {
            await logins.Remove(service, folder);
            throw refusal is null ? new OperationCanceledException(cancellation) : new LoginException(refusal);
        }
        ManagedLogins.Keep(folder);
        // 다시 로그인한 계정이나 같은 계정으로 앱이 앞서 만든 로그인은 쓰지 않는다.
        foreach (var login in Entries.Select(entry => entry.Account).Where(account => account.Id == found.Id || account.Id == expected?.Id)
            .SelectMany(account => account.Logins).Where(login => login.Kind == LoginKind.Managed).ToArray()) await logins.Remove(service, login.Reference);
        await Connected(found);
        return found.Id;
    }

    /// <summary>로그인을 더하거나 다시 로그인한 뒤에 부른다. 숨긴 계정이면 다시 보이고 새 값을 묻는다.</summary>
    private async Task Connected(Account account)
    {
        await Show(account, true);
        // 방금 실패한 계정은 새로고침이 그 실패를 그대로 돌려준다.
        var access = monitor.Contents.Records.GetValueOrDefault(account.Id)?.Problem is null ? Access.Refresh : Access.SignedIn;
        _ = monitor.Refresh([.. monitor.Accounts.Where(shown => shown.Id == account.Id)], access);
    }

    private static Login? WebLogin(Account account) => account.Logins.FirstOrDefault(login => login.Kind == LoginKind.Web);

    /// <summary>claude.ai 세션 키의 주인을 확인하고 저장한다. 하지 못하면 까닭이 담긴 <see cref="LoginException"/>을 던진다.</summary>
    public async Task ConnectWeb(string sessionKey, Account? expected, CancellationToken cancellation = default)
    {
        var found = await core.WebOrganizations(sessionKey);
        cancellation.ThrowIfCancellationRequested();
        var accepted = UsageRules.Accept(new(found, expected));
        var chosen = accepted.Owner ?? throw new LoginException(accepted.Refusal ?? "");
        web.Save(sessionKey, found, chosen.OrganizationId);
        await Find();
        var shown = Entries.FirstOrDefault(entry => entry.Account.Logins.Any(login => login.Reference == AgentUsage.WebLogins.IdOf(sessionKey)) && entry.Account.Owner.OrganizationId == chosen.OrganizationId);
        if (shown is not null) await Connected(shown.Account);
        await AddOrganizations(AgentUsage.WebLogins.IdOf(sessionKey), found);
    }

    /// <summary>웹 로그인 하나로 볼 수 있는 조직이 늘었는지 본다.</summary>
    public async Task FindOrganizations()
    {
        foreach (var login in web.All)
        {
            if (DateTimeOffset.UtcNow - organizationsFoundAt.GetValueOrDefault(login.Id) < TimeSpan.FromHours(1)) continue;
            organizationsFoundAt[login.Id] = DateTimeOffset.UtcNow;
            if (web.SessionKey(login.Id) is not { } key) continue;
            try
            {
                await AddOrganizations(login.Id, await core.WebOrganizations(key, login.Organizations[0]));
            }
            catch (LoginException)
            {
                // 조회할 때 같은 까닭이 계정의 상태로 나온다.
            }
        }
    }

    /// <summary>새로 찾은 조직은 숨긴 채로 더하고 사용자가 켜게 한다.</summary>
    private async Task AddOrganizations(string id, IReadOnlyList<Owner> found)
    {
        if (web.All.FirstOrDefault(login => login.Id == id) is not { } login) return;
        var added = found.Where(owner => login.Organizations.All(known => known.OrganizationId != owner.OrganizationId)).ToList();
        if (added.Count == 0) return;
        var ids = added.Select(owner => $"claude:{owner.AccountId}|{owner.OrganizationId}").Where(one => Entries.All(entry => entry.Account.Id != one));
        preferences.Change(current => current with { Settings = current.Settings with { Hidden = [.. current.Settings.Hidden.Union(ids)] } });
        web.Show(id, [.. login.Organizations, .. added]);
        await Find();
    }

    /// <summary>같은 웹 로그인으로 보고 있어 지우면 함께 사라질 다른 계정</summary>
    public IReadOnlyList<Account> SharingWebLogin(Account account) =>
        WebLogin(account) is not { } login ? [] : [.. Entries.Select(entry => entry.Account).Where(other => other.Id != account.Id && other.Logins.SequenceEqual([login]))];

    /// <summary>앱이 만들었거나 사용자가 추가한 로그인. 나머지는 이 앱이 지우지 않는다.</summary>
    public IReadOnlyList<Login> Removable(Account account)
    {
        var added = preferences.Current.Folders.GetValueOrDefault(account.Service.Key(), []);
        return [.. account.Logins.Where(login => login.Kind is LoginKind.Managed or LoginKind.Web || login.Kind == LoginKind.Folder && added.Contains(login.Reference, FolderPath.Comparer))];
    }

    /// <summary>하지 못하면 보여 줄 글을 돌려준다. 다른 로그인으로 계속 보이는 계정의 기록은 남긴다.</summary>
    /// <param name="confirmed">지워도 된다고 사용자가 확인한 로그인. 그사이 달라졌으면 지우지 않는다.</param>
    public async Task<string?> Remove(Account account, IReadOnlyList<Login> confirmed)
    {
        // 조회하는 중에 토큰을 갱신하고 있을 수 있다.
        while (monitor.Checking.Contains(account.Id)) await Task.Delay(200);
        var current = Entries.FirstOrDefault(entry => entry.Account.Id == account.Id)?.Account;
        if (current is null || !Removable(current).ToHashSet().SetEquals(confirmed)) return ChangedMeanwhile;
        string? problem = null;
        IReadOnlyList<Account> gone = [current, .. SharingWebLogin(current)];
        foreach (var login in confirmed)
        {
            if (login.Kind == LoginKind.Managed) problem ??= await logins.Remove(account.Service, login.Reference);
            else if (login.Kind == LoginKind.Web) web.Remove(login.Reference);
            else preferences.Change(current => current with
            {
                Folders = new Dictionary<string, IReadOnlyList<string>>(current.Folders)
                {
                    [account.Service.Key()] = [.. current.Folders[account.Service.Key()].Where(folder => !FolderPath.Comparer.Equals(folder, login.Reference))],
                },
            });
        }
        await Find();
        foreach (var one in gone.Where(one => Entries.All(entry => entry.Account.Id != one.Id))) await monitor.Forget(one.Id);
        return problem;
    }

    /// <summary>앱이 만든 로그인을 모두 로그아웃하고 지운다. 하지 못한 계정의 이름을 돌려준다.</summary>
    public async Task<IReadOnlyList<string>> RemoveEveryLogin()
    {
        var left = new List<string>();
        foreach (var account in Entries.Select(entry => entry.Account).ToList())
        {
            foreach (var login in account.Logins.Where(login => login.Kind == LoginKind.Managed))
            {
                while (monitor.Checking.Contains(account.Id)) await Task.Delay(200);
                if (await logins.Remove(account.Service, login.Reference) is not null) left.Add(account.Name);
            }
        }
        await Find();
        return left;
    }

    // 기본 로그인 전환

    public Task<Prompt?> PlanSwitch(Account account) => core.PlanSwitch(account.Service, account.Name);

    /// <summary>하지 못하면 보여 줄 글을 돌려준다.</summary>
    /// <param name="programs">끝내도 된다고 사용자가 확인한 프로그램</param>
    public async Task<string?> Switch(Account account, IReadOnlyList<string> programs)
    {
        if (Switching is not null) return Say("다른 계정으로 바꾸는 중입니다. 끝난 뒤 다시 시도하세요.", "Another account switch is in progress. Try again when it finishes.");
        if (Entries.FirstOrDefault(entry => entry.Account.Id == account.Id)?.Exchange is not { } exchange)
            return ChangedMeanwhile;
        Switching = account.Id;
        Changed?.Invoke();
        var before = preferences.Current.Settings.SwitchedTo?.GetValueOrDefault(account.Service.Key());
        // 자리를 바꾼 뒤 목록을 다시 찾기 전에 옛 자리로 묻지 않는다.
        monitor.Pause(Entries.Select(entry => entry.Account)
            .Where(other => other.Id == account.Id || other.Service == account.Service && other.Logins.Any(login => login.Kind == LoginKind.Default))
            .Select(other => other.Id));
        try
        {
            // 확인하는 동안에는 바뀐 로그인을 다른 프로그램이 되돌린 것으로 보지 않는다.
            Expect(account.Service, null);
            var problem = await core.Switch(exchange, programs);
            Expect(account.Service, problem is null ? exchange.Chosen.Owner : before);
            return problem;
        }
        finally
        {
            // 기록을 쓰지 못해도 다음 전환과 조회를 막지 않는다. 바뀐 자리는 다시 찾아서 안다.
            Switching = null;
            await Find();
            monitor.Pause([]);
        }
    }

    /// <summary>다음에 찾을 때 기본 로그인의 주인이 이 계정이 아니면 알린다.</summary>
    private void Expect(Service service, Owner? owner) => preferences.Change(current =>
    {
        var expected = new Dictionary<string, Owner>(current.Settings.SwitchedTo ?? new Dictionary<string, Owner>());
        if (owner is null) expected.Remove(service.Key()); else expected[service.Key()] = owner;
        return current with { Settings = current.Settings with { SwitchedTo = expected } };
    });

    /// <summary>지난번에 끊긴 전환을 한 번 되돌려 본다.</summary>
    public Task<Recovery> RecoverSwitch() => core.RecoverSwitch();

    /// <summary>다른 프로그램이 로그인을 쓰고 있으면 풀릴 때까지 다시 해 본다. 되돌리지 못하면 사용자에게 물어볼 글을 돌려준다.</summary>
    public async Task<Prompt?> Settle(Recovery recovery)
    {
        if (recovery.Kind != RecoveryKind.Waiting) return recovery.Prompt;
        while (recovery.Kind == RecoveryKind.Waiting)
        {
            // 강제로 끝난 앱이 남긴 잠금은 1분이 지나야 주인이 없는 것으로 본다.
            await Task.Delay(TimeSpan.FromSeconds(15));
            recovery = await core.RecoverSwitch();
        }
        await Find();
        return recovery.Prompt;
    }

    public Task DiscardSwitch() => core.DiscardSwitch();

    /// <summary>앱을 끝내기 전에 전환을 멈춘다. 로그인을 바꾸기 시작했으면 끝나기를 기다린다.</summary>
    public async Task Stop()
    {
        await core.StopSwitching();
        // 계정을 확인하는 중이었으면 바꾼 것이 없고, 바꾸다가 끊기면 다음에 켤 때 되돌린다.
        for (var tries = 0; Switching is not null && tries < 200; tries++) await Task.Delay(50);
    }

    private Task Change(Func<AccountSettings, AccountSettings> change)
    {
        preferences.Change(current => current with { Settings = change(current.Settings) });
        return Find();
    }
}
