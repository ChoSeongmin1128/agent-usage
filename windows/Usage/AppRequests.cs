using System.Text.Json.Nodes;

namespace AgentUsage;

/// <summary>계정과 상관없이 앱이 맡는 일</summary>
public interface IAppActions
{
    /// <summary>스토어에서 받지 않은 앱이면 거짓이다.</summary>
    bool CheckForUpdates();
    bool OpensAtLogin { get; set; }
    /// <summary>윈도우에서 꺼 두어 앱이 켤 수 없는 까닭</summary>
    string? StartupNote { get; }
}

/// <summary>
/// 명령(<c>agentusage set</c>, <c>agentusage account</c> 등)이 맡긴 일을 한다. 화면에서 하는 것과 같은 코드를 쓰고,
/// 되돌리기 어려운 일은 사용자에게 묻는다. 만든 스레드에서 일한다.
/// </summary>
public sealed class AppRequests : IDisposable
{
    private readonly UsageCore core;
    private readonly PreferenceStore preferences;
    private readonly AccountManager accounts;
    private readonly AccountLogins logins;
    private readonly UsageMonitor monitor;
    private readonly AccountActions actions;
    private readonly IAccountScreen screen;
    private readonly IAppActions app;
    private readonly FileSystemWatcher watcher;
    private readonly SynchronizationContext context = SynchronizationContext.Current!;

    public AppRequests(UsageCore core, PreferenceStore preferences, AccountManager accounts, AccountLogins logins, UsageMonitor monitor, AccountActions actions, IAccountScreen screen, IAppActions app)
    {
        (this.core, this.preferences, this.accounts, this.logins) = (core, preferences, accounts, logins);
        (this.monitor, this.actions, this.screen, this.app) = (monitor, actions, screen, app);
        Directory.CreateDirectory(core.Requests);
        // 새 파일을 다 쓴 뒤에 이름을 바꿔 놓는다.
        watcher = new FileSystemWatcher(core.Requests, "*.json") { NotifyFilter = NotifyFilters.FileName };
        watcher.Renamed += (_, _) => context.Post(_ => _ = Take(), null);
        watcher.Created += (_, _) => context.Post(_ => _ = Take(), null);
    }

    public Task Start()
    {
        watcher.EnableRaisingEvents = true;
        // 명령이 앱을 켜면서 맡긴 일
        return Take();
    }

    public void Dispose() => watcher.Dispose();

    private async Task Take()
    {
        // 사용자를 기다리는 일이 다음 일을 막지 않게 한다.
        foreach (var request in await core.TakeRequests()) _ = Handle(request);
    }

    private async Task Handle(AppRequest request)
    {
        _ = core.Log(Say("명령", "command"), $"{request.Request.Kind} {request.Request.Key}".TrimEnd());
        RequestReply? reply;
        try
        {
            reply = await Perform(request);
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException)
        {
            reply = RequestReply.Refused(RequestRefusal.CannotWrite);
        }
        if (reply is not null) await core.Answer(request.Id, reply);
    }

    /// <summary>지금 답할 것이 없으면 null이다.</summary>
    private async Task<RequestReply?> Perform(AppRequest request)
    {
        var body = request.Request;
        switch (body.Kind)
        {
            case "settings": return RequestReply.Done(UsageRules.Settings(preferences.Current, SystemSettings));
            case "set": return Set(body.Key ?? "", body.Value ?? "");
            case "accounts":
                await accounts.Find();
                return RequestReply.Done(new JsonArray([.. Summaries()]));
            case "login": return await SignIn(body, request.Id);
            case "import": return RequestReply.Refused(RequestRefusal.NoImport);
            case "update": return app.CheckForUpdates() ? RequestReply.Done() : RequestReply.Refused(RequestRefusal.NoUpdates);
            case "reset":
                var outcome = await Asking(request.Id, () => actions.Reset(isCommand: true, problem => core.Answer(request.Id, RequestReply.Failed(problem))));
                return outcome.IsDone ? null : Reply(outcome);
        }
        if (accounts.Entries.FirstOrDefault(entry => entry.Account.Id == body.Account) is not { } entry) return RequestReply.Refused(RequestRefusal.AccountNotFound);
        switch (body.Kind)
        {
            case "rename": await accounts.Rename(entry.Account, body.Value ?? ""); break;
            case "show" or "hide": await accounts.Show(entry.Account, body.Kind == "show"); break;
            case "move": await accounts.Move(entry.Account.Id, body.Place ?? 0); break;
            case "terminal" when entry.Exchange is null: return RequestReply.Refused(RequestRefusal.NotForTerminal);
            case "terminal": return Reply(await Asking(request.Id, () => actions.UseInTerminal(entry.Account, isCommand: true)));
            case "remove": return Reply(await Asking(request.Id, () => actions.Remove(entry.Account, isCommand: true)));
            // 명령이 앱보다 새 판일 수 있다.
            default: return RequestReply.Refused(RequestRefusal.Unknown);
        }
        return RequestReply.Done();
    }

    private async Task<ActionOutcome> Asking(string id, Func<Task<ActionOutcome>> act)
    {
        await core.Answer(id, RequestReply.Waiting(RequestStep.Confirm));
        return await act();
    }

    private static RequestReply Reply(ActionOutcome outcome) => outcome.IsDone ? RequestReply.Done()
        : outcome.Problem is { } problem ? RequestReply.Failed(problem) : RequestReply.Refused(RequestRefusal.Declined);

    // 설정

    /// <summary>윈도우가 맡은 설정. 스토어 앱의 업데이트는 스토어가 정한다.</summary>
    private Dictionary<string, bool> SystemSettings => new() { ["app.open-at-login"] = app.OpensAtLogin };

    private RequestReply Set(string key, string value)
    {
        if (UsageRules.Setting(key, value, preferences.Current, SystemSettings) is not { } change) return RequestReply.Refused(RequestRefusal.SettingNotSaved);
        if (change.IsRefused) return RequestReply.Failed(change.Text);
        if (change.Preferences is { } json && AppPreferences.From(json) is { } next) preferences.Change(_ => next);
        if (change.System is JsonArray { Count: 2 } system)
        {
            var isOn = system[1]!.GetValue<bool>();
            app.OpensAtLogin = isOn;
            if (app.OpensAtLogin != isOn) return RequestReply.Failed(app.StartupNote ?? Say("Windows가 자동 시작을 막고 있습니다.", "Windows is blocking startup for this app."));
        }
        return RequestReply.Done(new JsonObject { ["text"] = change.Text });
    }

    // 계정

    private IEnumerable<JsonNode> Summaries()
    {
        var hidden = accounts.Entries.Where(entry => !entry.IsShown).Select(entry => entry.Account).ToList();
        var rows = monitor.Rows(preferences.Current.Style).Concat(monitor.Rows(hidden, preferences.Current.Style)).ToDictionary(row => row.Account.Id);
        foreach (var entry in accounts.Entries)
        {
            var (account, row) = (entry.Account, rows.GetValueOrDefault(entry.Account.Id));
            var terminal = account.Logins.Any(login => login.Kind == LoginKind.Default) ? "current" : entry.Exchange is null ? "none" : "available";
            yield return new JsonObject
            {
                ["id"] = account.Id, ["service"] = account.Service.Key(), ["name"] = account.Name, ["email"] = account.Owner.Email,
                ["organization"] = account.Owner.OrganizationName, ["detail"] = row?.Detail ?? "", ["is_shown"] = entry.IsShown,
                ["is_in_menu_bar"] = row?.IsInMenuBar ?? false, ["terminal"] = terminal, ["can_remove"] = accounts.Removable(account).Count > 0,
                ["status"] = row is { HasProblem: true } ? row.Status : "",
            };
        }
    }

    /// <summary>로그인은 사용자가 브라우저에서 마친다.</summary>
    private async Task<RequestReply> SignIn(AppRequestBody body, string id)
    {
        if (body.Service is not { } service) return RequestReply.Refused(RequestRefusal.Unknown);
        var (line, login) = logins.Start(service, accounts.Entries.FirstOrDefault(entry => entry.Account.Id == body.Account)?.Account);
        if (line is null) return RequestReply.Refused(RequestRefusal.WebLogin);
        if (login is null)
        {
            screen.ShowAccounts();
            return RequestReply.Refused(RequestRefusal.ChooseInApp);
        }
        await Tell(id, line);
        var ending = await login;
        if (ending.Kind == LoginEndingKind.Failed) logins.Cancel(service);
        return ending.Kind switch
        {
            LoginEndingKind.SignedIn => RequestReply.Done(new JsonObject { ["name"] = ending.Text }),
            LoginEndingKind.Cancelled => RequestReply.Refused(RequestRefusal.LoginCancelled),
            _ => RequestReply.Failed(ending.Text),
        };
    }

    /// <summary>로그인하는 동안 사용자가 할 일을 명령에 알린다.</summary>
    private async Task Tell(string id, LoginLine line)
    {
        LoginLine? told = null;
        while (logins.Lines.GetValueOrDefault(line.Service) is { IsRunning: true } now && now.Id == line.Id)
        {
            if (now != told)
            {
                told = now;
                if (now is { Step: LoginStep.Waiting, IsOpen: false }) logins.OpenBrowser(line.Service);
                else if (now is { Step: LoginStep.Waiting, NeedsCode: true })
                {
                    screen.ShowAccounts();
                    await core.Answer(id, RequestReply.Waiting(RequestStep.Code));
                }
                else if (now.Step == LoginStep.Waiting) await core.Answer(id, RequestReply.Waiting(RequestStep.Browser));
                else if (now.Step == LoginStep.Installing) await core.Answer(id, RequestReply.Waiting(RequestStep.Install));
            }
            await Task.Delay(100);
        }
    }
}
