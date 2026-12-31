using System.Diagnostics;

namespace AgentUsage.Tests;

[TestClass]
public sealed class AccountManagerTests
{
    private readonly FakeHome home = new();
    private readonly FakeClaude claude;
    private readonly FakeHost server = new() { Session = "key" };

    public AccountManagerTests() => claude = new(home);

    [TestCleanup]
    public void CleanUp() => home.Dispose();

    private (AccountManager Accounts, UsageMonitor Monitor) Make()
    {
        var core = new UsageCore(home.Paths.Usage, server);
        var monitor = new UsageMonitor(core, new ActivityMonitor(home.Paths));
        var logins = new ManagedLogins(home.Paths, claude.Command, folder => Directory.Delete(folder, recursive: true));
        return (new AccountManager(home.Paths, new AccountDirectory(home.Paths, new Antigravity(home.Paths, find: () => null)), core, monitor, logins), monitor);
    }

    /// <summary>가짜 CLI로 하는 로그인</summary>
    private LoginRun Through(Service service, Action<string>? started = null) => folder =>
    {
        var id = Guid.NewGuid().ToString();
        started?.Invoke(id);
        server.Cli = claude.Script;
        return new UsageCore(home.Paths.Usage, server).SignIn(id, service, folder, _ => { });
    };

    private static string[] Names(IEnumerable<Account> accounts) => [.. accounts.Select(account => account.Name)];

    [TestMethod]
    public void WhatTheUserChoseIsKeptAndShown() => OneThread.Run(async () =>
    {
        home.AddClaude(home.At(".claude"), "a", "team", isDefault: true);
        home.AddClaude(home.At(".claude-b"), "b", "team");
        home.AddClaude(home.At(".claude-c"), "c", "team");
        var (accounts, monitor) = Make();
        using var _ = monitor;
        await accounts.Find();
        CollectionAssert.AreEqual(new[] { "a@example.com", "b@example.com", "c@example.com" }, Names(monitor.Accounts));

        await accounts.Move(accounts.Entries[2].Account.Id, 1);
        await accounts.Rename(accounts.Entries[0].Account, "  회사 ");
        await accounts.Show(accounts.Entries[2].Account, false);
        CollectionAssert.AreEqual(new[] { "회사", "c@example.com" }, Names(monitor.Accounts));
        CollectionAssert.AreEqual(new[] { true, true, false }, accounts.Entries.Select(entry => entry.IsShown).ToArray());

        // 다시 켜도 그대로다.
        var (again, other) = Make();
        using var __ = other;
        await again.Find();
        CollectionAssert.AreEqual(new[] { "회사", "c@example.com" }, Names(other.Accounts));
        await again.Rename(again.Entries[0].Account, "");
        await again.Show(again.Entries[2].Account, true);
        CollectionAssert.AreEqual(new[] { "a@example.com", "c@example.com", "b@example.com" }, Names(other.Accounts));
    });

    [TestMethod]
    public void ChangesMadeWhileSearchingAreNotOverwritten() => OneThread.Run(async () =>
    {
        home.AddClaude(home.At(".claude"), "a", "team", isDefault: true);
        home.AddClaude(home.At(".claude-b"), "b", "team");
        var (accounts, monitor) = Make();
        using var _ = monitor;
        await accounts.Find();
        var searching = accounts.Find();
        await Task.WhenAll(searching, accounts.Rename(accounts.Entries[0].Account, "회사"), accounts.Show(accounts.Entries[1].Account, false), accounts.Find());
        CollectionAssert.AreEqual(new[] { "회사" }, Names(monitor.Accounts));
    });

    [TestMethod]
    public void AServiceWithoutALoginIsOfferedUntilItIsHidden() => OneThread.Run(async () =>
    {
        home.AddClaude(home.At(".claude"), "a", "team", isDefault: true);
        var (accounts, monitor) = Make();
        using var _ = monitor;
        await accounts.Find();
        CollectionAssert.AreEqual(new[] { new MissingService(Service.Codex, IsShown: true), new MissingService(Service.Antigravity, IsShown: true) }, accounts.Missing.ToArray());
        await accounts.Hide(Service.Codex);
        CollectionAssert.AreEqual(new[] { new MissingService(Service.Codex, IsShown: false), new MissingService(Service.Antigravity, IsShown: true) }, accounts.Missing.ToArray());
    });

    [TestMethod]
    public void ALoginMadeInTheTerminalIsReadWithoutWaiting() => OneThread.Run(async () =>
    {
        home.AddClaude(home.At(".claude"), "user", "org", isDefault: true);
        server.TokenProblem = Problem.LoginExpired;
        var (accounts, monitor) = Make();
        using var _ = monitor;
        await accounts.Find();
        await monitor.Refresh();
        for (var tries = 0; tries < 500 && monitor.Checking.Count > 0; tries++) await Task.Delay(10);
        UsageRecord Record() => monitor.Contents.Records[accounts.Entries.Single().Account.Id];
        Assert.AreEqual(Problem.LoginExpired, Record().Problem);

        server.TokenProblem = null;
        await monitor.Refresh();
        Assert.AreEqual(Problem.LoginExpired, Record().Problem, "방금 물은 계정은 다시 묻지 않음");
        await accounts.SignedIn();
        Assert.IsNull(Record().Problem, $"{Record().Problem}");
        Assert.IsNotNull(Record().Reading);
    });

    /// <summary>안내를 읽도록 창이 남아 있어도 끝난 것을 안다. 사용자가 창을 먼저 닫아도 다시 읽는다.</summary>
    [TestMethod]
    public void AnAddedFolderIsFoundOnce() => OneThread.Run(async () =>
    {
        home.AddClaude(home.At("다른 곳"), "a", "team");
        var (accounts, monitor) = Make();
        using var _ = monitor;
        await accounts.Find();
        Assert.IsEmpty(accounts.Entries);
        await accounts.AddFolder(Service.Claude, home.At("다른 곳") + @"\");
        await accounts.AddFolder(Service.Claude, home.At("다른 곳").ToUpperInvariant());
        Assert.HasCount(1, accounts.Entries);
        Assert.HasCount(1, new AccountPreferenceStore(home.Paths.AccountPreferences).Current.Folders["claude"]);
    });

    private int ManagedFolders => Directory.Exists(home.Paths.ClaudeAccounts) ? Directory.GetDirectories(home.Paths.ClaudeAccounts).Length : 0;

    [TestMethod]
    public void AnAccountIsAddedAndRemovedInTheApp() => OneThread.Run(async () =>
    {
        var (accounts, monitor) = Make();
        using var _ = monitor;
        claude.WillChoose("a");
        await accounts.SignIn(Service.Claude, null, Through(Service.Claude));
        var added = accounts.Entries.Single().Account;
        Assert.AreEqual(("a@example.com", LoginKind.Managed), (added.Name, added.Logins.Single().Kind));

        var again = await Assert.ThrowsExactlyAsync<LoginException>(() => accounts.SignIn(Service.Claude, null, Through(Service.Claude)));
        StringAssert.Contains(again.Message, "이미 있는 계정입니다: a@example.com");
        Assert.AreEqual(added.Logins.Single(), accounts.Entries.Single().Account.Logins.Single(), "먼저 연결한 로그인은 그대로");

        // 숨긴 계정에 다시 로그인하면 새 로그인으로 바뀌고 다시 보인다.
        await accounts.Show(added, false);
        await accounts.SignIn(Service.Claude, added, Through(Service.Claude));
        Assert.IsTrue(accounts.Entries.Single().IsShown);
        Assert.AreNotEqual(added.Logins.Single(), accounts.Entries.Single().Account.Logins.Single());
        Assert.AreEqual(1, ManagedFolders);

        // 모두 지울 때도 로그아웃하지 못한 계정은 남기고 알린다.
        home.Write(home.At("offline"), "");
        CollectionAssert.AreEqual(new[] { "a@example.com" }, (await accounts.RemoveEveryLogin()).ToArray());
        File.Delete(home.At("offline"));

        claude.WillChoose("b");
        var other = await Assert.ThrowsExactlyAsync<LoginException>(() => accounts.SignIn(Service.Claude, added, Through(Service.Claude)));
        StringAssert.Contains(other.Message, "다른 계정으로 로그인했습니다: b@example.com");
        Assert.AreEqual(1, ManagedFolders);

        home.Write(home.At("offline"), "");
        StringAssert.Contains(await Remove(accounts, added), "로그아웃하지 못했습니다");
        Assert.HasCount(1, accounts.Entries);
        File.Delete(home.At("offline"));
        Assert.IsNull(await Remove(accounts, added));
        Assert.IsEmpty(accounts.Entries);
        Assert.AreEqual(0, ManagedFolders);
        Assert.IsFalse(monitor.Contents.Records.ContainsKey(added.Id));
    });

    /// <summary>주인을 모르던 계정은 다시 로그인하면 식별자가 달라진다. 다른 계정으로 보지 않고 앞 로그인을 바꾼다.</summary>
    [TestMethod]
    public void AnAccountWhoseOwnerWasUnknownCanSignInAgain() => OneThread.Run(async () =>
    {
        var (accounts, monitor) = Make();
        using var _ = monitor;
        claude.WillChoose("a");
        await accounts.SignIn(Service.Claude, null, Through(Service.Claude));
        home.Write(Path.Combine(accounts.Entries.Single().Account.Logins.Single().Reference, ".claude.json"), new { oauthAccount = new { accountUuid = "a", emailAddress = "a@example.com" } });
        await accounts.Find();
        var unknown = accounts.Entries.Single().Account;
        StringAssert.StartsWith(unknown.Id, "claude:directory:");

        await accounts.SignIn(Service.Claude, unknown, Through(Service.Claude));
        Assert.AreEqual("claude:a|team", accounts.Entries.Single().Account.Id);
        Assert.AreEqual(1, ManagedFolders);
    });

    [TestMethod]
    public void ALoginRunsInsideTheTable() => OneThread.Run(async () =>
    {
        var (accounts, monitor) = Make();
        using var _ = monitor;
        server.Cli = claude.Script;
        var (opened, copied) = (new List<string>(), new List<string>());
        var logins = new AccountLogins(accounts, new UsageCore(home.Paths.Usage, server), link => opened.Add(link.AbsoluteUri), copied.Add);
        async Task Until(Func<bool> isDone)
        {
            for (var tries = 0; tries < 400 && !isDone(); tries++) await Task.Delay(25);
            Assert.IsTrue(isDone(), $"{logins.Lines.Values.FirstOrDefault()}");
        }
        // 고를 계정이 없으면 가짜 CLI는 기다린다.
        logins.Start(Service.Claude);
        await Until(() => logins.Lines[Service.Claude].Step == LoginStep.Waiting);
        var line = logins.Lines[Service.Claude];
        Assert.AreEqual((true, false), (line.IsOpen, line.NeedsCode), "윈도우에서는 CLI가 브라우저를 열고 저절로 끝남");
        logins.CopyLink(Service.Claude);
        CollectionAssert.AreEqual(new[] { "https://claude.ai/oauth/authorize?short" }, copied);
        Assert.IsTrue(logins.Lines[Service.Claude].NeedsCode, "복사한 링크는 코드를 보여 줌");
        logins.ShowWays(Service.Claude);
        Assert.IsFalse(logins.IsRunning);
        CollectionAssert.AreEqual(new[] { LoginWay.Cli, LoginWay.Web, LoginWay.SessionKey, LoginWay.Folder }, logins.Lines[Service.Claude].Ways.ToArray());

        claude.WillChoose("a");
        logins.Choose(Service.Claude, LoginWay.Cli);
        await Until(() => logins.Lines.Count == 0);
        Assert.AreEqual("a@example.com", accounts.Entries.Single().Account.Name);
        Assert.Contains("claude:a|team", logins.Added);

        logins.Start(Service.Claude);
        await Until(() => !logins.IsRunning);
        StringAssert.StartsWith(logins.Lines[Service.Claude].Problem, "이미 있는 계정입니다: a@example.com");
        logins.Cancel(Service.Claude);
        Assert.IsEmpty(logins.Lines);
        await logins.Stop();
    });

    /// <summary>화면 대신 사용자의 답을 정해 둔다.</summary>
    private sealed class FakeScreen : IAccountScreen, IAppActions
    {
        internal Consent Answer { get; set; } = Consent.Refused;
        internal List<Confirmation> Asked { get; } = [];
        internal int TimesShown { get; private set; }
        internal Func<string, Task>? EraseFailed { get; private set; }
        internal Account? WebLogin { get; private set; }

        public bool OpensAtLogin { get; set; }
        public string? StartupNote => null;
        public bool CheckForUpdates() => false;
        public void ShowAccounts() => TimesShown++;
        public bool IsSigningInToWeb => WebLogin is not null;
        public void SignInToWeb(Account? expected, bool asksForKey) => WebLogin = expected;
        public Task<string?> ChooseFolder(string variable) => Task.FromResult<string?>(null);
        public void Erase(Func<string, Task>? failed) => EraseFailed = failed;
        public Task<Consent> Ask(Confirmation confirmation)
        {
            Asked.Add(confirmation);
            return Task.FromResult(Answer);
        }
    }

    private static Task<string?> Remove(AccountManager accounts, Account account) =>
        accounts.Remove(account, accounts.Removable(accounts.Entries.Single(entry => entry.Account.Id == account.Id).Account));

    [TestMethod]
    public void AnAgentChangesSettingsAndAccountsInTheRunningApp() => OneThread.Run(async () =>
    {
        home.AddClaude(home.At(".claude"), "a", "team", isDefault: true);
        home.AddClaude(home.At(".claude-b"), "b", "team");
        var (accounts, monitor) = Make();
        using var _ = monitor;
        await accounts.Find();
        var core = new UsageCore(home.Paths.Usage, server);
        var preferences = new PreferenceStore(home.Paths.Preferences);
        var screen = new FakeScreen();
        server.Cli = claude.Script;
        var opened = new List<string>();
        var logins = new AccountLogins(accounts, core, link => opened.Add(link.AbsoluteUri), _ => { });
        using var requests = new AppRequests(core, preferences, accounts, logins, monitor, new AccountActions(accounts, logins, monitor, screen), screen, screen);
        await requests.Start();
        Task<int> Run(params string[] words) => Task.Run(() => core.Run(words, "1"));

        Assert.AreEqual(0, await Run("set", "menu-bar.shape", "battery"));
        Assert.AreEqual(0, await Run("set", "popover.items", "weekly,reset-credits"));
        Assert.AreEqual(0, await Run("set", "popover.opacity", "60"));
        Assert.AreEqual((BarShape.Battery, 60), (preferences.Current.BarShape, preferences.Current.DetachedOpacity));
        Assert.AreEqual(0, await Run("set", "popover.opacity", "0"));
        Assert.AreEqual(2, await Run("set", "popover.opacity", "101"));
        Assert.AreEqual(0, preferences.Current.DetachedOpacity);
        CollectionAssert.AreEqual(new[] { ScreenItem.Weekly, ScreenItem.ResetCredits }, preferences.Current.PopoverItems.ToArray());
        Assert.AreEqual(0, await Run("set", "app.open-at-login", "on"));
        Assert.IsTrue(screen.OpensAtLogin);
        Assert.AreEqual(2, await Run("set", "menu-bar.shape", "star"));
        Assert.AreEqual(1, await Run("set", "app.auto-update", "on"), "스토어가 정하는 설정");
        Assert.AreEqual(0, await Run("settings", "--json"));

        Assert.AreEqual(0, await Run("account", "rename", "a@example.com", "회사"));
        Assert.AreEqual(0, await Run("account", "move", "회사", "2"));
        Assert.AreEqual(0, await Run("account", "hide", "b@example.com"));
        CollectionAssert.AreEqual(new[] { ("b@example.com", false), ("회사", true) }, accounts.Entries.Select(entry => (entry.Account.Name, entry.IsShown)).ToArray());
        Assert.AreEqual(0, await Run("account", "show", "b@example.com"));
        Assert.AreEqual(1, await Run("account", "remove", "회사"), "이 앱이 만들지 않은 로그인");
        Assert.IsEmpty(screen.Asked);
        Assert.AreEqual(1, await Run("account", "terminal", "b@example.com"), "사용자가 취소함");
        StringAssert.StartsWith(screen.Asked.Single().Message, "터미널의 agentusage 명령이 요청했습니다.");
        screen.Answer = Consent.Busy;
        Assert.AreEqual(1, await Run("account", "terminal", "b@example.com"), "다른 물음이 떠 있음");
        screen.Answer = Consent.Given;
        // 지우는 일은 앱이 끝나면서 한다. 지우지 못하면 까닭을 답한다.
        var refused = Run("reset");
        while (screen.EraseFailed is null) await Task.Delay(20);
        await screen.EraseFailed("지우지 못함");
        Assert.AreEqual(1, await refused);

        claude.WillChoose("c");
        Assert.AreEqual(0, await Run("login", "claude"));
        Assert.HasCount(3, accounts.Entries);
        Assert.IsEmpty(opened, "윈도우에서는 CLI가 브라우저를 엶");

        Assert.AreEqual(0, await Run("log", "on", "--for", "30m"));
        Assert.AreEqual("30m", (await core.ReadDetailedLog())?.Remaining);
        await core.Log("앱", $"me@example.com {home.At("x")}");
        var log = string.Join("\n", await core.LogLines(100));
        StringAssert.Contains(log, "명령  set menu-bar.shape");
        Assert.DoesNotContain("@", log);
        Assert.DoesNotContain(home.Paths.Home, log);
    });

    [TestMethod]
    public void AWebLoginShowsTheChosenOrganizations() => OneThread.Run(async () =>
    {
        var (accounts, monitor) = Make();
        using var _ = monitor;
        await accounts.ConnectWeb("key-1", null);
        var team = accounts.Entries[0].Account;
        Assert.AreEqual(("claude:user|team", LoginKind.Web), (team.Id, team.Logins.Single().Kind));
        Assert.DoesNotContain("key-1", File.ReadAllText(home.Paths.WebLogins), "키를 그대로 적지 않음");
        Assert.AreEqual("key-1", await new WindowsHost(home.Paths).ClaudeSession(team.Logins.Single()));

        CollectionAssert.AreEqual(new[] { ("team", true), ("home", false) }, accounts.Entries.Select(entry => (entry.Account.Owner.OrganizationId, entry.IsShown)).ToArray(), "다른 조직은 숨긴 줄로 나옴");
        await accounts.Show(accounts.Entries[1].Account, true);
        Assert.AreEqual("claude:user|home", accounts.SharingWebLogin(team).Single().Id);

        // 다시 로그인하면 키만 바뀌고 보던 조직은 그대로다.
        await accounts.ConnectWeb("key-2", accounts.Entries[1].Account);
        Assert.HasCount(2, accounts.Entries);
        Assert.AreEqual(WebLogins.IdOf("key-2"), new WebLogins(home.Paths.WebLogins).All.Single().Id);

        server.WebUser = "other";
        await Assert.ThrowsExactlyAsync<LoginException>(() => accounts.ConnectWeb("key-3", team));
        Assert.HasCount(1, new WebLogins(home.Paths.WebLogins).All);
        server.WebUser = "user";
        await accounts.FindOrganizations();
        Assert.HasCount(2, accounts.Entries, "이미 아는 조직은 다시 더하지 않음");
        Assert.IsNull(await Remove(accounts, accounts.Entries[0].Account));
        Assert.IsEmpty(accounts.Entries);
        Assert.IsEmpty(new WebLogins(home.Paths.WebLogins).All);
    });

    [TestMethod]
    public void OnlyTheKeyIsTakenFromAPastedCookie()
    {
        foreach (var pasted in new[] { "abc", " sessionKey=abc; Path=/ ", "\"abc\"", "SESSIONKEY=\"abc\"" }) Assert.AreEqual("abc", WebLogins.Normalize(pasted));
    }

    [TestMethod]
    public void AnUnfinishedLoginLeavesNothing() => OneThread.Run(async () =>
    {
        var (accounts, monitor) = Make();
        using var _ = monitor;
        var core = new UsageCore(home.Paths.Usage, server);
        await Assert.ThrowsAsync<OperationCanceledException>(() => accounts.SignIn(Service.Claude, null, Through(Service.Claude, id => Task.Delay(300).ContinueWith(done => core.CancelSignIn(id)))));
        Assert.AreEqual(0, ManagedFolders);

        // 로그인하다가 앱이 끝난 폴더만 정리한다.
        var (left, kept) = (Path.Combine(home.Paths.ClaudeAccounts, Guid.NewGuid().ToString()), Path.Combine(home.Paths.ClaudeAccounts, Guid.NewGuid().ToString()));
        home.Write(Path.Combine(left, ".agentusage-login"), "");
        home.Write(Path.Combine(kept, "settings.json"), "{}");
        new ManagedLogins(home.Paths, claude.Command, folder => Directory.Delete(folder, true)).CleanUp();
        Assert.AreEqual(kept, Directory.GetDirectories(home.Paths.ClaudeAccounts).Single());
    });

    [TestMethod]
    public void ALoginMadeElsewhereIsOnlyLeftOut() => OneThread.Run(async () =>
    {
        home.AddClaude(home.At(".claude"), "a", "team", isDefault: true);
        home.AddClaude(home.At("O'Brien"), "b", "team");
        var (accounts, monitor) = Make();
        using var _ = monitor;
        await accounts.AddFolder(Service.Claude, home.At("O'Brien"));
        var (standard, added) = (accounts.Entries[0].Account, accounts.Entries[1].Account);
        Assert.IsEmpty(accounts.Removable(standard));
        // 그 자리에 다시 로그인해 터미널에서도 풀리게 한다.
        var places = new List<string?>();
        foreach (var account in new[] { standard, added })
        {
            await accounts.SignIn(Service.Claude, account, folder =>
            {
                places.Add(folder);
                return Task.FromResult(new SignInOutcome(SignInOutcomeKind.Finished));
            });
        }
        CollectionAssert.AreEqual(new[] { null, home.At("O'Brien") }, places);
        Assert.AreEqual(0, ManagedFolders);
        Assert.IsNull(await Remove(accounts, added));
        Assert.AreEqual("a@example.com", accounts.Entries.Single().Account.Name);
        Assert.IsTrue(File.Exists(home.At("O'Brien", ".credentials.json")));
    });

    [TestMethod]
    public void AFileHeldForAMomentIsStillWritten()
    {
        var file = home.Paths.WindowState;
        home.Write(file, "1");
        var held = new FileStream(file, FileMode.Open, FileAccess.Read, FileShare.Read);
        // 다른 시험이 스레드 풀을 다 쓰고 있어도 제때 놓는다.
        var release = new Thread(() =>
        {
            Thread.Sleep(60);
            held.Dispose();
        });
        release.Start();
        AtomicFile.Write(file, "2");
        Assert.AreEqual("2", File.ReadAllText(file));
        release.Join();
    }

    /// <summary>지울지 묻는 사이에 다른 로그인이 생기면 확인하지 않은 것까지 지우지 않는다.</summary>
    [TestMethod]
    public void OnlyTheConfirmedLoginsAreRemoved() => OneThread.Run(async () =>
    {
        var (accounts, monitor) = Make();
        using var _ = monitor;
        claude.WillChoose("a");
        await accounts.SignIn(Service.Claude, null, Through(Service.Claude));
        var account = accounts.Entries.Single().Account;
        var screen = new FakeScreen { Answer = Consent.Given };
        var actions = new AccountActions(accounts, new AccountLogins(accounts, new UsageCore(home.Paths.Usage, server), _ => { }, _ => { }), monitor, screen);
        var confirmed = accounts.Removable(account);
        await accounts.SignIn(Service.Claude, account, Through(Service.Claude));
        StringAssert.Contains(await accounts.Remove(account, confirmed), "그사이 로그인이 바뀌었습니다");
        Assert.HasCount(1, accounts.Entries);

        Assert.IsTrue((await actions.Remove(accounts.Entries.Single().Account)).IsDone);
        StringAssert.Contains(screen.Asked.Single().Message, "이 앱에서 만든 Claude Code 로그인을 로그아웃하고 지웁니다.");
        Assert.IsEmpty(accounts.Entries);
    });

    /// <summary>끝난 뒤 앱이 확인하는 동안 취소하면 저장하지 않고, 만들던 폴더도 남기지 않는다.</summary>
    [TestMethod]
    public void ACancelledLoginKeepsNothing() => OneThread.Run(async () =>
    {
        var (accounts, monitor) = Make();
        using var _ = monitor;
        claude.WillChoose("a");
        using var cancellation = new CancellationTokenSource();
        LoginRun run = async folder =>
        {
            var outcome = await Through(Service.Claude)(folder);
            Assert.IsEmpty((await Task.Run(new AccountDirectory(home.Paths, new Antigravity(home.Paths, find: () => null)).List)).Entries, "확인하기 전에는 목록에 없음");
            cancellation.Cancel();
            return outcome;
        };
        await Assert.ThrowsExactlyAsync<OperationCanceledException>(() => accounts.SignIn(Service.Claude, null, run, cancellation.Token));
        Assert.AreEqual(0, ManagedFolders);

        await Assert.ThrowsExactlyAsync<OperationCanceledException>(() => accounts.ConnectWeb("key-1", null, cancellation.Token));
        Assert.IsEmpty(new WebLogins(home.Paths.WebLogins).All);
    });

    /// <summary>폴더를 만들지 못한 것 같은 뜻밖의 일이 나도 다시 할 수 있고 앱도 끝난다.</summary>
    [TestMethod]
    public void AnUnexpectedFailureCanBeRetried() => OneThread.Run(async () =>
    {
        var (accounts, monitor) = Make();
        using var _ = monitor;
        server.Cli = claude.Script;
        claude.WillChoose("a");
        home.Write(home.Paths.ClaudeAccounts, "폴더 자리에 있는 파일");
        var logins = new AccountLogins(accounts, new UsageCore(home.Paths.Usage, server), _ => { }, _ => { });
        var failed = await logins.Start(Service.Claude).Ending!;
        Assert.AreEqual(LoginEndingKind.Failed, failed.Kind);
        Assert.AreEqual(LoginStep.Failed, logins.Lines[Service.Claude].Step);
        File.Delete(home.Paths.ClaudeAccounts);
        logins.Retry(Service.Claude);
        var (line, ending) = logins.Start(Service.Claude);
        Assert.AreEqual(logins.Lines[Service.Claude], line, "하고 있는 로그인을 함께 기다림");
        Assert.AreEqual(new LoginEnding(LoginEndingKind.SignedIn, "a@example.com"), await ending!);
        await logins.Stop();
    });

    [TestMethod]
    public void WebLoginsThatCannotBeReadAreKept()
    {
        var file = home.Paths.WebLogins;
        var logins = new WebLogins(file);
        var owner = new Owner("a", "team", "a@example.com");
        logins.Save("key-1", [owner], "team");
        var known = File.ReadAllText(file);
        home.Write(file, known.Replace("\"logins\":[", "\"logins\":[{\"id\":\"web-new\",\"origin\":3},"));
        logins.Save("key-2", [owner with { AccountId = "b" }], "team");
        Assert.HasCount(2, logins.All);
        StringAssert.Contains(File.ReadAllText(file), "web-new", "이 판이 모르는 로그인은 남긴다");

        home.Write(file, "깨진 파일");
        Assert.ThrowsExactly<IOException>(() => logins.Save("key-3", [owner], "team"));
        Assert.AreEqual("깨진 파일", File.ReadAllText(file));
    }

    [TestMethod]
    public void AChangeThatWasNotSavedCanBeSavedAgain()
    {
        var store = new PreferenceStore(home.Paths.Preferences);
        AppPreferences Battery(AppPreferences now) => now with { BarShape = BarShape.Battery };
        Directory.CreateDirectory(home.Paths.Preferences);
        Exception? refused = null;
        try
        {
            store.Change(Battery);
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException)
        {
            refused = exception;
        }
        Assert.IsNotNull(refused);
        Assert.AreEqual(BarShape.Ring, store.Current.BarShape);
        Directory.Delete(home.Paths.Preferences);
        store.Change(Battery);
        Assert.AreEqual(BarShape.Battery, new PreferenceStore(home.Paths.Preferences).Current.BarShape);
    }

    [TestMethod]
    public void NoAlertIsWantedWhenNothingIsChosen()
    {
        Assert.IsTrue(new AppPreferences().Alerts.WantsAny);
        Assert.IsFalse((new AppPreferences() with { AlertItems = [] }).Alerts.WantsAny);
        Assert.IsFalse((new AppPreferences() with { AlertsAtRemaining = [] }).Alerts.WantsAny);
    }

    [TestMethod]
    public void AWindowRemembersItsPlace()
    {
        var store = new WindowStateStore(home.Paths.WindowState);
        Assert.AreEqual(new WindowState(), store.Current);
        store.Change(state => state with { IsDetached = true, IsOpen = true, X = -1200, Y = 40, Service = Service.Codex });
        Assert.AreEqual(new WindowState(true, true, -1200, 40, Service.Codex), new WindowStateStore(home.Paths.WindowState).Current);
        home.Write(home.Paths.WindowState, """{"service":"hexagon"}""");
        Assert.AreEqual(new WindowState(), new WindowStateStore(home.Paths.WindowState).Current);
    }
}
