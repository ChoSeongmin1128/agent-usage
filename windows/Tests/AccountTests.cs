namespace AgentUsage.Tests;

[TestClass]
public sealed class AccountTests
{
    private readonly FakeHome home = new();
    private AccountDirectory Directory => new(home.Paths, new Antigravity(home.Paths, find: () => null));

    [TestCleanup]
    public void CleanUp() => home.Dispose();

    [TestMethod]
    public void EveryLoginOnThisPcIsFound()
    {
        var managed = Path.Combine(home.Paths.ClaudeAccounts, Guid.NewGuid().ToString());
        home.AddClaude(home.At(".claude"), "a", "team", isDefault: true);
        home.AddClaude(home.At(".claude-회사"), "b", "team");
        home.AddClaude(home.At("다른 곳"), "c", "team");
        home.AddClaude(managed, "a", "team");
        home.AddClaude(Path.Combine(home.Paths.ClaudeAccounts, "앱이 만들지 않음"), "d", "team");
        home.AddCodex(home.At(".codex"), "x", "one");
        home.AddCodex(home.At(".codex_work"), "x", "two");
        System.IO.Directory.CreateDirectory(home.At(".claude-비어 있음"));
        new AccountPreferenceStore(home.Paths.AccountPreferences).Change(preferences => preferences with
        {
            Folders = new Dictionary<string, IReadOnlyList<string>> { ["claude"] = [home.At("다른 곳"), home.At(".CLAUDE-회사")] },
            Settings = preferences.Settings with { Hidden = ["claude:b|team"], Aliases = new Dictionary<string, string> { ["codex:x@example.com|two"] = "팀" } },
        });

        var entries = Directory.List().Entries;
        CollectionAssert.AreEqual(
            new[] { "claude:a|team", "claude:b|team", "claude:c|team", "codex:x@example.com|one", "codex:x@example.com|two" },
            entries.Select(entry => entry.Account.Id).ToArray());
        CollectionAssert.AreEqual(new[] { true, false, true, true, true }, entries.Select(entry => entry.IsShown).ToArray());
        CollectionAssert.AreEqual(
            new[] { LoginKind.Default, LoginKind.Managed }, entries[0].Account.Logins.Select(login => login.Kind).ToArray());
        Assert.AreEqual("x@example.com (one)", entries[3].Account.Name);
        Assert.AreEqual("팀", entries[4].Account.Name);
    }

    [TestMethod]
    public void ARepeatedEmailIsLeftOutOfTheNameButNotOfTheHelp()
    {
        const string email = "a@example.com", personal = email + "'s Organization";
        Found In(string organization, string? name) => new(new(LoginKind.Web, "web-" + organization), new("a", organization, email, name));
        IReadOnlyList<Account> Accounts(AccountSettings settings, params Found[] found) =>
            [.. UsageRules.Accounts(new Dictionary<string, IReadOnlyList<Found>> { ["claude"] = found }, settings).Entries.Select(entry => entry.Account)];
        void Same(string shown, string[] full, Account account)
        {
            Assert.AreEqual(shown, account.ShownName);
            CollectionAssert.AreEqual(full, account.FullNames.ToArray());
        }

        var both = Accounts(AccountSettings.Empty, In("one", personal), In("two", "Acme"));
        Same("Organization", ["Organization", personal], both[0]);
        Same("Acme", ["Acme", email], both[1]);
        Assert.AreEqual("a@example.com (Acme)", both[1].Name);

        var renamed = Accounts(AccountSettings.Empty with { Aliases = new Dictionary<string, string> { ["claude:a|one"] = "집" } }, In("one", personal), In("two", "Acme"));
        Same("집", ["집", personal], renamed[0]);
        Same("Acme", ["Acme", email], renamed[1]);

        Same(email, [email], Accounts(AccountSettings.Empty, In("one", personal)).Single());
        Same("Acme two (a@example.com)", ["Acme two (a@example.com)"], Accounts(AccountSettings.Empty, In("one", "Acme"), In("two", "Acme"))[1]);
    }

    [TestMethod]
    public void AFolderWithoutBothFilesIsNotALogin()
    {
        home.AddClaude(home.At(".claude"), "a", "team", isDefault: true);
        File.Delete(home.At(".claude", ".credentials.json"));
        home.Write(home.At(".codex", "auth.json"), "{ 쓰는 중");
        Assert.IsEmpty(Directory.List().Entries);
    }

    [TestMethod]
    public void OneBrokenSettingDoesNotResetTheOthers()
    {
        var store = new AccountPreferenceStore(home.Paths.AccountPreferences);
        home.Write(home.Paths.AccountPreferences, """{"settings":3,"folders":{"codex":["C:\\a"]}}""");
        Assert.AreEqual(AccountSettings.Empty, store.Current.Settings);
        Assert.AreEqual(@"C:\a", store.Current.Folders["codex"].Single());
    }

    [TestMethod]
    public void ATokenIsExpiredALittleEarlyAndItsRevisionFollowsTheFile()
    {
        var now = DateTimeOffset.UtcNow;
        var login = ClaudeCodeLogin.In(home.At(".claude-a"));
        Assert.IsNull(login.Token(now));
        home.AddClaude(login.Folder, "a", "team", now.AddMinutes(10));
        var token = login.Token(now)!;
        Assert.AreEqual(("token-a", false), (token.Value, token.IsExpired));
        Assert.IsTrue(login.Token(now.AddMinutes(6))!.IsExpired);
        Assert.AreEqual(token.Revision, login.Token(now)!.Revision);
        home.AddClaude(login.Folder, "a", "team", now.AddMinutes(20));
        Assert.AreNotEqual(token.Revision, login.Token(now)!.Revision);
    }

    [TestMethod]
    public void AFolderIsWrittenTheWayTheDiskHasIt()
    {
        System.IO.Directory.CreateDirectory(home.At("Work", "Claude"));
        Assert.AreEqual(home.At("Work", "Claude"), FolderPath.Normalize(home.At("work").Replace('\\', '/') + "/CLAUDE/"));
        Assert.AreEqual(home.At("Work", "없음"), FolderPath.Normalize(home.At("WORK", "없음")));
    }
}
