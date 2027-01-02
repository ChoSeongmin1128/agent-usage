#if DEBUG
using System.Runtime.InteropServices.WindowsRuntime;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.Graphics.Imaging;
using Windows.Storage.Streams;

namespace AgentUsage;

/// <summary>사용자의 화면을 가리지 않고 실제 화면을 확인하는 개발용 기능. 견본 값으로 그려 <c>AGENTUSAGE_CAPTURE</c> 폴더에 저장하고 끝난다.</summary>
internal sealed class Captures(string folder)
{
    internal static string? Folder => Environment.GetEnvironmentVariable("AGENTUSAGE_CAPTURE");

    /// <summary>README에 넣을 그림만 그린다. 문제가 없는 계정만 넣고 크게 그린다.</summary>
    private static bool IsForReadme => Purpose?.StartsWith("readme") == true;

    /// <summary><c>readme</c>, <c>readmeClaude</c>(Claude 계정 하나만)</summary>
    internal static string? Purpose => Environment.GetEnvironmentVariable("AGENTUSAGE_CAPTURE_PURPOSE");

    private readonly Grid stage = new();

    internal async Task Run()
    {
        Directory.CreateDirectory(folder);
        var window = new Window { Content = stage };
        // 화면 밖에 두어 사용자의 창을 가리거나 입력을 가져가지 않는다.
        window.AppWindow.IsShownInSwitchers = false;
        window.AppWindow.MoveAndResize(new(-20_000, -20_000, 1_600, 1_800));
        window.AppWindow.Show(activateWindow: false);
        try
        {
            foreach (var isDark in new[] { true, false })
            {
                var (look, suffix) = (new Look(isDark), isDark ? "dark" : "light");
                await (IsForReadme ? RunReadme(look, suffix) : RunAll(look, suffix));
            }
        }
        catch (Exception exception)
        {
            await File.WriteAllTextAsync(Path.Combine(folder, "error.txt"), exception.ToString());
        }
        window.Close();
    }

    private static readonly PopoverActions actions = new(() => { }, _ => { }, _ => { }, () => { }, () => { }, () => { }, () => { }, () => 100, _ => { }, _ => { }, new(_ => { }, _ => { }, _ => { }, _ => { }, _ => { }, () => { }));

    private async Task RunReadme(Look look, string suffix)
    {
        foreach (var preset in Enum.GetValues<PopoverPreset>())
        {
            var preferences = new AppPreferences { PopoverPreset = preset };
            var content = new PopoverContent(Samples.ForReadme(preferences), preferences, Service.Claude, IsDetached: false, new Dictionary<Service, ServiceIssue>(), []);
            await Save(new PopoverView(content, look, actions, 700).Make(), look, $"{preset}-{suffix}", scale: 2);
        }
        var both = new AppPreferences { BarLimits = BarLimits.Both };
        await Save(new BarView(Samples.ForReadme(both), both, look).Make(), look, $"bar-{suffix}", scale: 2);
    }

    private async Task RunAll(Look look, string suffix)
    {
        var issues = new Dictionary<Service, ServiceIssue> { [Service.Claude] = new(Say("Claude Code 응답이 느림", "Slow responses in Claude Code"), "https://status.claude.com", Say("조사 중", "Investigating")) };
        foreach (var preset in Enum.GetValues<PopoverPreset>())
        {
            var preferences = new AppPreferences { PopoverPreset = preset };
            var content = new PopoverContent(Samples.Rows(preferences), preferences, Service.Claude, IsDetached: false, issues, []);
            await Save(new PopoverView(content, look, actions, 700).Make(), look, $"popover-{preset}-{suffix}");
            // 떼어 낸 창은 평소와 마우스를 올렸을 때, 계정이 여럿일 때와 Claude만 쓸 때가 다르다.
            (string, IReadOnlyList<AccountRow>)[] owners = preset == PopoverPreset.Regular ? [] : [("all", content.Rows), ("two", [.. content.Rows.Take(2)]), ("one", [content.Rows[1]])];
            foreach (var (name, rows) in owners)
            {
                var detached = new PopoverView(content with { IsDetached = true, Rows = rows, Issues = new Dictionary<Service, ServiceIssue>() }, look, actions, 700);
                await Save(detached.Make(), look, $"detached-{preset}-{name}-{suffix}");
                detached = new PopoverView(content with { IsDetached = true, Rows = rows }, look, actions, 700);
                var view = detached.Make();
                detached.IsPointerOver = true;
                await Save(view, look, $"detached-{preset}-{name}-over-{suffix}");
            }
        }
        foreach (var preset in new[] { PopoverPreset.Table, PopoverPreset.Ring, PopoverPreset.Strip }) await RunSmall(preset, look, suffix, issues);
        foreach (var preset in new[] { PopoverPreset.Compact, PopoverPreset.Regular, PopoverPreset.Continuous })
        {
            var preferences = new AppPreferences { PopoverPreset = preset };
            var content = new PopoverContent(Samples.SameEmail(Samples.Rows(preferences), hasSameNames: false), preferences, Service.Claude, IsDetached: false, new Dictionary<Service, ServiceIssue>(), []);
            await Save(new PopoverView(content, look, actions, 700).Make(), look, $"popover-{preset}-organizations-{suffix}");
        }
        // 보이는 항목을 모두 꺼도 빈 창이 되지 않는다.
        foreach (var preset in new[] { PopoverPreset.Compact, PopoverPreset.Table, PopoverPreset.Ring, PopoverPreset.Strip })
        {
            var nothing = new AppPreferences { PopoverPreset = preset, PopoverItems = [] };
            var content = new PopoverContent([Samples.Rows(nothing)[1]], nothing, Service.Claude, IsDetached: true, new Dictionary<Service, ServiceIssue>(), []);
            await Save(new PopoverView(content, look, actions, 700).Make(), look, $"detached-{preset}-nothing-{suffix}");
        }
        var none = new PopoverContent([], new(), Service.Claude, IsDetached: false, new Dictionary<Service, ServiceIssue>(), []);
        await Save(new PopoverView(none, look, actions, 700).Make(), look, $"popover-empty-{suffix}");
        await Save(new PopoverView(none with { Missing = Services.All, OpensAtLogin = false }, look, actions, 700).Make(), look, $"popover-first-{suffix}");
        var started = none with { Rows = Samples.Started(), Missing = [Service.Codex], OpensAtLogin = true };
        await Save(new PopoverView(started, look, actions, 700).Make(), look, $"popover-started-{suffix}");
        foreach (var shape in Enum.GetValues<BarShape>())
        {
            var preferences = new AppPreferences { BarShape = shape };
            (string Name, AppPreferences Preferences)[] cases =
            [
                ("one", preferences), ("both", preferences with { BarLimits = BarLimits.Both, ShowsOtherAccountsInBar = true }),
                ("bare", preferences with { BarLimits = BarLimits.Both, ShowsServiceIconsInBar = false, ShowsResetInBar = false }),
            ];
            foreach (var (name, chosen) in cases) await Save(new BarView(Samples.Rows(chosen), chosen, look).Make(), look, $"bar-{shape}-{name}-{suffix}");
            var both = cases[1].Preferences;
            foreach (var detail in new[] { BarDetail.NoResets, BarDetail.Picture })
                await Save(new BarView(Samples.Rows(both), both, look).Accounts(detail), look, $"bar-{shape}-{detail}-{suffix}");
        }
        // 폭이 줄면 짧은 모습으로 바뀌고, 가장 짧은 것도 들어가지 않으면 아무것도 보이지 않는다.
        var fitting = new StackPanel { Spacing = 8 };
        foreach (var width in new[] { 600, 230, 140, 60 })
        {
            var view = new BarView(Samples.Rows(new()), new(), look).Make().With(view => view.HorizontalAlignment = HorizontalAlignment.Right);
            fitting.Children.Add(new Border { Width = width, Height = 48, Background = look.Fill(0.1), HorizontalAlignment = HorizontalAlignment.Left, Child = view });
        }
        await Save(fitting, look, $"bar-fitting-{suffix}");
        await RunSettings(look, suffix);
        var summary = new PopoverContent(Samples.Rows(new()), new(), Service.Claude, IsDetached: false, issues, []);
        await Save(new SummaryView(summary, look).Make(), look, $"summary-{suffix}");
    }

    /// <summary>창이 내용에 맞게 좁아지므로 이름의 길이, 시각 형식, 계정 수가 다른 경우를 모두 본다.</summary>
    private async Task RunSmall(PopoverPreset preset, Look look, string suffix, IReadOnlyDictionary<Service, ServiceIssue> issues)
    {
        var none = new Dictionary<Service, ServiceIssue>();
        var usual = new AppPreferences { PopoverPreset = preset, PopoverItems = [ScreenItem.FiveHour, ScreenItem.Weekly, ScreenItem.ResetCredits] };
        async Task Draw(string name, AppPreferences preferences, Func<IReadOnlyList<AccountRow>, IReadOnlyList<AccountRow>> pick, IReadOnlyDictionary<Service, ServiceIssue> shown, params Service[] missing) =>
            await Save(new PopoverView(new(pick(Samples.Rows(preferences)), preferences, Service.Claude, IsDetached: false, shown, missing), look, actions, 700, 700).Make(), look, $"{preset.ToString().ToLowerInvariant()}-{name}-{suffix}", scale: 2);
        async Task DrawDetached(string name, Func<IReadOnlyList<AccountRow>, IReadOnlyList<AccountRow>> pick, bool isOver = false)
        {
            var detached = new PopoverView(new(pick(Samples.Rows(usual)), usual, Service.Claude, IsDetached: true, none, []), look, actions, 700);
            var view = detached.Make();
            detached.IsPointerOver = isOver;
            await Save(view, look, $"{preset.ToString().ToLowerInvariant()}-detached-{name}{(isOver ? "-over" : "")}-{suffix}", scale: 2);
        }
        static IReadOnlyList<AccountRow> Four(IReadOnlyList<AccountRow> rows) => [.. rows.Where(row => !row.NeedsConnecting)];
        AccountRow Named(AccountRow row, string name, string? note) => row with { Account = row.Account with { Name = name }, TableNote = note };
        await Draw("usual", usual, rows => rows, issues);
        await Draw("hour12", usual with { ResetTime = ResetTime.Hour12 }, rows => [rows[0] with { FiveHour = rows[0].FiveHour! with { Percent = "100%", Fill = 1, Reset = Say("오후 10:58", "10:58 PM") } }, .. rows.Skip(1)], none);
        await Draw("remaining", usual with { ResetTime = ResetTime.Remaining }, rows => rows, none);
        await Draw("weekly", usual with { PopoverItems = [ScreenItem.Weekly] }, rows => rows, none);
        await Draw("one", usual, rows => [rows[0]], none);
        await Draw("one-plain", usual, rows => [rows[1]], none);
        await Draw("one-issue", usual, rows => [rows[0]], issues);
        await Draw("one-missing", usual, rows => [rows[0]], none, Service.Codex, Service.Antigravity);
        await Draw("long", usual, rows =>
        [
            Named(rows[0], "very.long.address@example.com (Example Inc.)", "↺ 2"), Named(rows[1], "very.long.address@example.com (" + Say("개인", "Personal") + ")", null),
            Named(rows[2], "very.long.address@example.com (Example Inc.)", null), rows[3] with { FiveHour = null, TableNote = Say("3시간 전", "3h ago"), BriefNote = Say("3시간 전", "3h ago"), StaleReason = Say("3시간 전", "3h ago") },
        ], none);
        await Draw("four", usual, Four, none);
        await Draw("organizations", usual, rows => Samples.SameEmail(rows, hasSameNames: false), none);
        await Draw("same-organizations", usual, rows => Samples.SameEmail(rows, hasSameNames: true), none);
        await Draw("many", usual, rows => [.. Four(rows), .. Four(rows).Take(3)], none);
        await Draw("nothing", usual with { PopoverItems = [ScreenItem.Models, ScreenItem.ResetCredits] }, rows => [.. rows.Take(2)], none);
        await DrawDetached("four", Four);
        await DrawDetached("four", Four, isOver: true);
        await DrawDetached("one", rows => [rows[0]]);
        await DrawDetached("one", rows => [rows[0]], isOver: true);
    }

    private async Task RunSettings(Look look, string suffix)
    {
        var rows = Samples.Rows(new());
        foreach (var (name, lines, logins) in AccountCases.All(rows))
        {
            var actions = new AccountsActions(_ => { }, _ => { }, (_, _) => { }, (_, _) => { }, (_, _) => { }, _ => { }, _ => { }, _ => { }, null);
            await Save(new AccountsView(lines, logins.ToDictionary(line => line.Service), look, actions).Make().With(view => (view.Width, view.Margin) = (552, new Thickness(24))), look, $"accounts-{name}-{suffix}");
        }
        var store = new PreferenceStore(Path.Combine(folder, "preferences.json"));
        var form = new PreferencesView(store, look, look, new SystemState(true, _ => { }, Say("Windows에서 이 앱의 자동 시작이 꺼져 있습니다.", "Startup for this app is turned off in Windows."), AreAlertsDenied: true, "1.0.0", () => { }, DetailedLog: "1h 40m"));
        form.Update(rows);
        await Save(form.Root.With(view => (view.Width, view.Margin) = (552, new Thickness(24))), look, $"preferences-{suffix}");
        // 긴 화면은 아래가 잘려 마지막 두 묶음을 따로 그린다.
        ((Border)stage.Children[0]).Child = null;
        var sections = (StackPanel)form.Root;
        while (sections.Children.Count > 2) sections.Children.RemoveAt(0);
        await Save(sections, look, $"preferences-end-{suffix}");
    }

    private async Task Save(FrameworkElement view, Look look, string name, double scale = 1)
    {
        var card = new Border { Background = look.Surface, Child = view, RequestedTheme = look.Theme, HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Top };
        var loaded = new TaskCompletionSource();
        card.Loaded += (_, _) => loaded.TrySetResult();
        stage.Children.Clear();
        FrameworkElement picture = scale == 1 ? card : new Viewbox { Child = card, HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Top };
        stage.Children.Add(picture);
        await loaded.Task;
        if (scale != 1) picture.Width = card.ActualWidth * scale;
        await Task.Delay(150);
        var bitmap = new RenderTargetBitmap();
        await bitmap.RenderAsync(picture);
        using var stream = new InMemoryRandomAccessStream();
        var encoder = await BitmapEncoder.CreateAsync(BitmapEncoder.PngEncoderId, stream);
        var pixels = (await bitmap.GetPixelsAsync()).ToArray();
        encoder.SetPixelData(BitmapPixelFormat.Bgra8, BitmapAlphaMode.Premultiplied, (uint)bitmap.PixelWidth, (uint)bitmap.PixelHeight, 96, 96, pixels);
        await encoder.FlushAsync();
        using var file = File.Create(Path.Combine(folder, name + ".png"));
        await stream.AsStreamForRead().CopyToAsync(file);
    }
}

/// <summary>계정 표의 모든 경우</summary>
internal static class AccountCases
{
    private static readonly LoginWay[] Claude = [LoginWay.Cli, LoginWay.Web, LoginWay.SessionKey, LoginWay.Folder];
    private static readonly LoginWay[] Codex = [LoginWay.Cli, LoginWay.Folder];

    internal static IEnumerable<(string Name, IReadOnlyList<AccountSetting> Lines, IReadOnlyList<LoginLine> Logins)> All(IReadOnlyList<AccountRow> rows)
    {
        AccountSetting Line(int index, TerminalUse terminal = TerminalUse.None, bool isShown = true, bool canRemove = false, bool isNew = false) =>
            new(rows[index] with { Detail = index == 0 ? "a@example.com, Acme" : "Plus" }, isShown, terminal, "", canRemove, isNew);
        AccountSetting Named(AccountSetting line, string name, string detail) => line with { Row = line.Row with { Account = line.Account with { Id = name + detail, Name = name }, Detail = detail } };
        AccountSetting Troubled(string name, string status, Fix? fix) => Named(Line(2), name, "") with { Row = rows[2] with { Account = rows[2].Account with { Id = name, Name = name }, Status = status, Fix = fix } };
        LoginLine Login(Service service, LoginStep step, bool isOpen = false, bool needsCode = false, string? problem = null, Account? account = null) => new(
            "1", service, account, account is null && service == Service.Claude ? Claude : account is null && service == Service.Codex ? Codex : [LoginWay.Cli], step,
            new Uri("https://claude.ai/"), isOpen, needsCode, needsCode, problem);
        var (mine, team, codex, agy) = (Line(0, TerminalUse.Current), Line(1, TerminalUse.Available, canRemove: true), Line(3, TerminalUse.Current), Line(4, TerminalUse.Current));
        const string address = "a-very-long-address-that-does-not-fit-in-the-table@subdomain.example.com";
        yield return ("all", [mine, team, Line(2, canRemove: true), Named(Line(1, isShown: false), "team@example.com (Side)", Say("웹 로그인", "Web login")), codex], []);
        yield return ("none", [], []);
        yield return ("problems", [Troubled("offline@example.com", Say("조회 실패", "Couldn't check"), null), Troubled("first@example.com", Say("Claude Code가 설치되지 않음", "Claude Code isn't installed"), new(Remedy.SignIn, Say("다시 로그인", "Sign In Again"))), codex, agy], []);
        yield return ("long", [Named(Line(0, TerminalUse.Switching, canRemove: true), address, address), Troubled(address, Say("로그인 만료", "Login expired"), new(Remedy.SignIn, Say("다시 로그인", "Sign In Again"))), .. Enumerable.Range(1, 5).Select(index => Named(codex, $"user{index}@example.com", "Business"))], []);
        yield return ("signed-in", [mine, Named(Line(1, isNew: true), "new@example.com", "Pro"), codex, agy], []);
        yield return ("starting", [mine], [Login(Service.Claude, LoginStep.Starting), Login(Service.Codex, LoginStep.Installing), Login(Service.Antigravity, LoginStep.Checking)]);
        yield return ("ready", [mine, codex], [Login(Service.Claude, LoginStep.Waiting), Login(Service.Codex, LoginStep.Waiting)]);
        yield return ("browser", [mine, codex], [Login(Service.Claude, LoginStep.Waiting, isOpen: true, needsCode: true), Login(Service.Codex, LoginStep.Waiting, isOpen: true)]);
        yield return ("ways", [mine], [Login(Service.Claude, LoginStep.Choosing)]);
        yield return ("failed", [mine, codex], [Login(Service.Claude, LoginStep.Failed, problem: Say("이미 있는 계정입니다: me@example.com. 브라우저에서 다른 계정으로 바꾼 뒤 다시 시도하세요.", "Already added: me@example.com. Switch accounts in the browser and try again.")), Login(Service.Codex, LoginStep.Failed, problem: Say("Codex를 설치하지 못했습니다. 인터넷 연결을 확인하세요.", "Couldn't install Codex. Check your internet connection."))]);
        yield return ("again", [mine, Line(2), codex], [Login(Service.Claude, LoginStep.Waiting, account: rows[2].Account)]);
    }
}

/// <summary>실제 계정 대신 그릴 견본</summary>
internal static class Samples
{
    /// <summary>처음 켠 때의 모습. Claude만 연결됐고 AGY는 로그인하지 않았다.</summary>
    internal static IReadOnlyList<AccountRow> Started()
    {
        Account Make(Service service, string name) => new(service.Key(), service, name, new Owner(), []);
        var signedOut = new Dictionary<string, UsageRecord> { ["antigravity"] = new(null, DateTimeOffset.Now, 1, Problem.LoginExpired) };
        var situation = new Situation([Make(Service.Antigravity, "Antigravity")], signedOut, new Dictionary<string, string>(), new Dictionary<string, NextCheck>(), []);
        return [Rows(new())[0], .. UsageRules.Rows(situation, new AppPreferences().Style, DateTimeOffset.Now)];
    }

    internal static IReadOnlyList<AccountRow> Rows(AppPreferences preferences) => Rows(preferences, isForReadme: false);

    /// <summary>Claude 계정의 이메일이 모두 같고 조직만 다르다. 이름은 실제 계정처럼 공용 코어가 정한다.</summary>
    /// <param name="hasSameNames">조직 이름도 겹치는지</param>
    internal static IReadOnlyList<AccountRow> SameEmail(IReadOnlyList<AccountRow> rows, bool hasSameNames)
    {
        const string email = "me@example.com";
        string[] names = [email + "'s Organization", "Example", hasSameNames ? "Example" : "Studio"];
        var found = names.Select((name, index) => new Found(new(LoginKind.Web, $"web-{index}"), new("user", $"id-00000{index}", email, name)));
        var accounts = UsageRules.Accounts(new Dictionary<string, IReadOnlyList<Found>> { ["claude"] = [.. found] }, AccountSettings.Empty).Entries.Select(entry => entry.Account).ToList();
        return [.. rows.Select((row, index) => index < accounts.Count ? row with { Account = accounts[index] } : row)];
    }

    /// <summary>다시 로그인해야 하거나 한도를 다 쓴 계정이 없는 견본</summary>
    internal static IReadOnlyList<AccountRow> ForReadme(AppPreferences preferences) => Rows(preferences, isForReadme: true);

    private static IReadOnlyList<AccountRow> Rows(AppPreferences preferences, bool isForReadme)
    {
        var now = DateTimeOffset.Now;
        Limit Make(string title, double used, double hoursLeft, bool isShort, bool isBase = true) => new(
            title, title, title, isBase, isShort ? 18_000 : 604_800, used, now.AddHours(hoursLeft), true);
        Reading Read(params Limit[] limits) => new(limits, null, null, null, null, null, now);
        (Account, UsageRecord) One(Service service, string name, Reading? reading, Problem? problem = null) =>
            (new Account($"{service.Key()}:{name}", service, name, new Owner(), []), new UsageRecord(reading, now, problem is null ? 0 : 2, problem));
        (Account Account, UsageRecord Record)[] all =
        [
            One(Service.Claude, isForReadme ? Say("개인", "Personal") : Say("회사", "Work"), Read(Make(Say("5시간", "5-hour"), 32, 2.3, true), Make(Say("주간", "Weekly"), 58, 105, false), Make("Fable", 12, 105, false, isBase: false)) with { ResetCredits = new(3, now.AddDays(9), now, [new("all", 2, now.AddDays(9)), new("five_hour", 1, now.AddDays(20))]) }),
            One(Service.Claude, isForReadme ? Say("회사", "Work") : Say("개인", "Personal"), Read(Make(Say("5시간", "5-hour"), isForReadme ? 65 : 81, 0.7, true), Make(Say("주간", "Weekly"), isForReadme ? 27 : 94, 60, false))),
            One(Service.Claude, "me@example.com", null, Problem.LoginExpired),
            One(Service.Codex, "me@example.com", Read(Make(Say("5시간", "5-hour"), 16, 3.9, true), Make(Say("주간", "Weekly"), isForReadme ? 45 : 100, 30, false)) with { Credits = new(true, false, 1_234.5) }),
            One(Service.Antigravity, "Antigravity", Read(Make(Say("Gemini 5시간", "Gemini 5-hour"), 2, 1.2, true), Make(Say("Gemini 주간", "Gemini weekly"), 26, 80, false))),
        ];
        if (isForReadme) all = [.. all.Where(one => one.Record.Problem is null)];
        if (Captures.Purpose == "readmeClaude") all = [all[0]];
        var situation = new Situation(
            [.. all.Select(one => one.Account)], all.ToDictionary(one => one.Account.Id, one => one.Record), new Dictionary<string, string>(),
            new Dictionary<string, NextCheck>(), []);
        return UsageRules.Rows(situation, preferences.Style, now);
    }
}
#endif
