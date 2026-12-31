namespace AgentUsage;

/// <summary>되돌리기 어려운 일을 사용자에게 묻고 한 결과</summary>
/// <param name="Problem">하지 못한 까닭. 사용자가 취소했으면 null이다.</param>
public sealed record ActionOutcome(bool IsDone, string? Problem = null)
{
    public static readonly ActionOutcome Done = new(true);
    public static readonly ActionOutcome Declined = new(false);
    public static ActionOutcome Failed(string problem) => new(false, problem);
}

/// <summary>사용자에게 보일 물음</summary>
/// <param name="Action">할 일. null이면 알리기만 한다.</param>
/// <param name="IsDestructive">되돌릴 수 없는 일. 실수로 Enter를 눌러도 하지 않는다.</param>
public sealed record Confirmation(string Title, string Message, string? Action = null, bool IsDestructive = false);

public enum Consent
{
    Given, Refused,
    /// <summary>다른 물음이 떠 있어 묻지 못했다.</summary>
    Busy,
}

/// <summary>계정을 다룰 때 필요한 창. 앱이 맡는다.</summary>
public interface IAccountScreen
{
    /// <summary>계정 표를 보인다.</summary>
    void ShowAccounts();
    Task<Consent> Ask(Confirmation confirmation);
    /// <param name="expected">다시 로그인하는 계정. 새 계정이면 null이다.</param>
    void SignInToWeb(Account? expected, bool asksForKey);
    bool IsSigningInToWeb { get; }
    /// <param name="variable">그 폴더를 가리키는 환경 변수</param>
    Task<string?> ChooseFolder(string variable);
    /// <summary>앱을 끝내면서 저장한 것을 모두 지운다.</summary>
    /// <param name="failed">지우지 못했을 때 까닭과 함께 부른다.</param>
    void Erase(Func<string, Task>? failed);
}

/// <summary>계정에 하는 일 가운데 사용자에게 묻거나 다른 창이 필요한 것. 화면에서 한 것과 명령이 시킨 것을 같은 코드로 한다.</summary>
public sealed class AccountActions
{
    private static readonly string FromCommand = Say("터미널의 agentusage 명령이 요청했습니다.\n\n", "Requested by the agentusage command in a terminal.\n\n");
    private static readonly string Changed = Say("그사이 로그인이 바뀌었습니다.", "The login changed meanwhile.");
    private readonly AccountManager accounts;
    private readonly AccountLogins logins;
    private readonly UsageMonitor monitor;
    private readonly IAccountScreen screen;

    public AccountActions(AccountManager accounts, AccountLogins logins, UsageMonitor monitor, IAccountScreen screen)
    {
        (this.accounts, this.logins, this.monitor, this.screen) = (accounts, logins, monitor, screen);
        logins.OtherChosen += (way, service, account) => _ = SignInAnotherWay(way, service, account);
    }

    /// <summary>로그인하거나 전환하는 중에는 앱을 다시 켜지 않는다.</summary>
    public bool IsBusy => logins.IsRunning || screen.IsSigningInToWeb || accounts.Switching is not null;

    /// <summary>계정 표에서 로그인한다.</summary>
    /// <param name="account">다시 로그인하는 계정. 새 계정이면 null이다.</param>
    public void SignIn(Service service, Account? account = null)
    {
        screen.ShowAccounts();
        logins.Start(service, account);
    }

    /// <summary>계정이 멈춘 까닭을 푼다.</summary>
    public void Fix(AccountRow row)
    {
        if (row.Fix?.Remedy == Remedy.Permit) _ = monitor.Refresh([row.Account]); else SignIn(row.Account.Service, row.Account);
    }

    private async Task SignInAnotherWay(LoginWay way, Service service, Account? account)
    {
        if (way != LoginWay.Folder)
        {
            screen.SignInToWeb(account, asksForKey: way == LoginWay.SessionKey);
            return;
        }
        if (await screen.ChooseFolder(service == Service.Claude ? "CLAUDE_CONFIG_DIR" : "CODEX_HOME") is not { } folder) return;
        var before = accounts.Entries.Count;
        await accounts.AddFolder(service, folder);
        if (accounts.Entries.Count == before) await screen.Ask(new(Say("이 폴더에서 새 로그인을 찾지 못했습니다", "No new login was found in this folder"), folder));
    }

    /// <summary>터미널에서 쓰는 로그인을 이 계정으로 바꾼다.</summary>
    public async Task<ActionOutcome> UseInTerminal(Account account, bool isCommand = false)
    {
        if (await accounts.PlanSwitch(account) is not { } plan) return ActionOutcome.Failed(Changed);
        if (await Ask(plan, isCommand) is { } refused) return refused;
        var problem = await accounts.Switch(account, plan.Programs);
        if (problem is not null) _ = SettleInterruptedSwitch(null);
        return await Finish(Say("터미널 로그인을 바꾸지 못했습니다", "Couldn't switch the terminal login"), problem, isCommand);
    }

    public async Task<ActionOutcome> Remove(Account account, bool isCommand = false)
    {
        // 물은 것만 지운다.
        var removable = accounts.Removable(account);
        if (removable.Count == 0) return ActionOutcome.Failed(Say("이 앱에서 지울 수 없는 로그인입니다. 숨길 수는 있습니다.", "This login can't be removed in this app. You can hide it instead."));
        var others = accounts.SharingWebLogin(account).Select(other => other.Name).ToList();
        var prompt = UsageRules.RemovalPrompt(account, [.. removable.Select(login => login.Kind)], others);
        if (await Ask(prompt, isCommand, isDestructive: true) is { } refused) return refused;
        return await Finish(Say("로그인을 지우지 못했습니다", "Couldn't remove the login"), await accounts.Remove(account, removable), isCommand);
    }

    /// <param name="failed">앱이 끝나면서 지우다 하지 못했을 때 까닭과 함께 부른다. 그래서 끝났다는 답은 지우러 끝낸다는 뜻이다.</param>
    public async Task<ActionOutcome> Reset(bool isCommand = false, Func<string, Task>? failed = null)
    {
        var codex = accounts.Entries.Select(entry => entry.Account).Where(account => account.Service == Service.Codex && account.Logins.Any(login => login.Kind == LoginKind.Managed));
        if (await Ask(UsageRules.ResetPrompt([.. codex.Select(account => account.Name)]), isCommand, isDestructive: true) is { } refused) return refused;
        var left = await accounts.RemoveEveryLogin();
        if (left.Count > 0 && await Ask(UsageRules.ResetAnywayPrompt(left), isCommand, isDestructive: true) is { } stopped) return stopped;
        screen.Erase(failed);
        return ActionOutcome.Done;
    }

    /// <summary>끊긴 전환을 되돌린다. 되돌리지 못하면 다음 전환이 막히므로, 보고 있던 로그인이 맞는지 사용자가 정한다.</summary>
    /// <param name="recovery">앱을 켜면서 이미 되돌려 본 결과. 없으면 지금 되돌려 본다.</param>
    public async Task SettleInterruptedSwitch(Recovery? recovery)
    {
        if (await accounts.Settle(recovery ?? await accounts.RecoverSwitch()) is not { } left) return;
        if (await screen.Ask(new(left.Title, left.Message, left.Confirm, IsDestructive: true)) == Consent.Given) await accounts.DiscardSwitch();
    }

    /// <summary>하라고 하면 null, 아니면 명령에 돌려줄 결과</summary>
    private async Task<ActionOutcome?> Ask(Prompt? prompt, bool isCommand, bool isDestructive = false)
    {
        if (prompt is null) return ActionOutcome.Declined;
        return await screen.Ask(new(prompt.Title, (isCommand ? FromCommand : "") + prompt.Message, prompt.Confirm, isDestructive)) switch
        {
            Consent.Given => null,
            Consent.Refused => ActionOutcome.Declined,
            _ => ActionOutcome.Failed(Say("앱이 다른 확인을 기다리고 있습니다. 먼저 답한 뒤 다시 하세요.", "The app is waiting for another confirmation. Answer it first, then try again.")),
        };
    }

    private async Task<ActionOutcome> Finish(string title, string? problem, bool isCommand)
    {
        if (problem is null) return ActionOutcome.Done;
        if (!isCommand) await screen.Ask(new(title, problem));
        return ActionOutcome.Failed(problem);
    }
}
