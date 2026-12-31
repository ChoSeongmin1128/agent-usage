using System.Text.Json.Nodes;
using System.Text.Json.Serialization;

namespace AgentUsage;

[JsonConverter(typeof(SnakeCaseEnumConverter<Access>))]
public enum Access
{
    /// <summary>팝오버를 열 때. 2분 안에 읽은 값이 있으면 그대로 쓴다.</summary>
    Open,
    /// <summary>10초 안에 묻지 않았으면 다시 묻는다.</summary>
    Refresh,
    /// <summary>앱 밖에서 하던 로그인이 끝났다. 읽지 못하던 계정은 바로 다시 묻고 나머지는 Open과 같다.</summary>
    SignedIn,
    /// <summary>사용자가 로그인 읽기를 허용하려고 눌렀다. 윈도우에는 확인 창이 없어 Refresh와 같다.</summary>
    Permit,
}

// 앱이 Rust에 시키는 일

[JsonConverter(typeof(SnakeCaseEnumConverter<CallKind>))]
internal enum CallKind { Ask, Contents, NextChecks, ServiceIssues, WebOrganizations, SelectMenuBarAccount, Forget, PlanSwitch, Switch, RecoverSwitch, DiscardSwitch, StopSwitching, SignIn, SignInStage, SignInCode, CancelSignIn, Log, DetailedLogUntil, SetDetailedLog, LogLines, TakeRequests, AnswerRequest }

internal sealed record Call(CallKind Kind)
{
    public Account? Account { get; init; }
    public Access? Access { get; init; }
    public IReadOnlyList<Account>? Accounts { get; init; }
    public Attention? Attention { get; init; }
    public Service? Service { get; init; }
    public string? AccountId { get; init; }
    public string? Session { get; init; }
    public Owner? Known { get; init; }
    public string? Name { get; init; }
    public Exchange? Exchange { get; init; }
    public IReadOnlyList<string>? Programs { get; init; }
    public string? Id { get; init; }
    public string? Folder { get; init; }
    public ulong? After { get; init; }
    public string? Code { get; init; }
    public string? Topic { get; init; }
    public string? Text { get; init; }
    public bool? IsDetailed { get; init; }
    public bool? IsOn { get; init; }
    public int? Count { get; init; }
    public RequestReply? Reply { get; init; }
}

/// <param name="Remaining">1h 40m</param>
public sealed record DetailedLog(DateTimeOffset Until, string Remaining);

/// <summary>명령이 앱에 맡긴 일</summary>
public sealed record AppRequest(string Id, AppRequestBody Request);

public sealed record AppRequestBody(string Kind, string? Key = null, string? Value = null, string? Account = null, Service? Service = null, int? Place = null);

/// <summary>명령이 기다리는 것</summary>
[JsonConverter(typeof(SnakeCaseEnumConverter<RequestStep>))]
public enum RequestStep { Confirm, Browser, Code, Install }

/// <summary>앱이 하지 않은 까닭</summary>
[JsonConverter(typeof(SnakeCaseEnumConverter<RequestRefusal>))]
public enum RequestRefusal
{
    Declined, AccountNotFound, NotForTerminal, WebLogin, ChooseInApp, LoginCancelled, SettingNotSaved, NoUpdates, NoImport, CannotWrite, Unknown,
}

/// <summary>명령에 하는 답. 기다리는 것과 하지 않은 까닭은 이름만 주고, 글은 core/src/cli/app.rs가 정한다.</summary>
/// <param name="Message">하다가 실패한 까닭</param>
public sealed record RequestReply(string State, RequestStep? Step = null, RequestRefusal? Reason = null, string? Message = null, JsonNode? Data = null)
{
    public static RequestReply Waiting(RequestStep step) => new("waiting", Step: step);
    public static RequestReply Done(JsonNode? data = null) => new("done", Data: data);
    public static RequestReply Refused(RequestRefusal reason) => new("refused", Reason: reason);
    public static RequestReply Failed(string message) => new("failed", Message: message);
}

/// <summary>설정 하나를 바꾼 결과. 앱에는 아직 옮기지 않았다.</summary>
/// <param name="System">바뀐 시스템 설정의 이름과 값</param>
/// <param name="Text">바뀐 내용이나 바꾸지 못한 까닭</param>
public sealed record SettingChange(string Text, JsonNode? Preferences = null, JsonNode? System = null, bool IsRefused = false);

[JsonConverter(typeof(SnakeCaseEnumConverter<SignInStageKind>))]
public enum SignInStageKind { Starting, Installing, Waiting, Checking }

/// <summary>로그인이 어디까지 왔는지. 글과 순서는 core/src/sign_in.rs에 있다.</summary>
/// <param name="Link">브라우저에서 열 로그인 페이지. 기다리는 단계에만 있다.</param>
/// <param name="IsOpen">CLI가 브라우저를 이미 열었는지</param>
/// <param name="ShowsCode">이 링크의 페이지가 코드를 보여 주는지. 그 코드를 앱에 넣어야 끝난다.</param>
public sealed record SignInStage(SignInStageKind Kind, string? Link = null, bool IsOpen = false, bool ShowsCode = false);

internal sealed record NextSignInStage(ulong Number, SignInStage Stage);

[JsonConverter(typeof(SnakeCaseEnumConverter<SignInOutcomeKind>))]
public enum SignInOutcomeKind { Finished, Cancelled, Failed }

public sealed record SignInOutcome(SignInOutcomeKind Kind, string? Message = null);

internal sealed record SwitchAnswer(string? Problem);

/// <summary>되돌리기 어려운 일을 하기 전에 사용자에게 물어볼 글</summary>
/// <param name="Programs">확인하면 끝낼 프로그램. 확인받은 그대로 돌려준다.</param>
public sealed record Prompt(string Title, string Message, string Confirm, IReadOnlyList<string> Programs);

[JsonConverter(typeof(SnakeCaseEnumConverter<RecoveryKind>))]
public enum RecoveryKind
{
    Settled,
    /// <summary>다른 프로그램이 로그인을 쓰고 있어 나중에 다시 해야 한다.</summary>
    Waiting,
    Stuck,
}

/// <summary>끊긴 전환을 되돌려 본 결과</summary>
/// <param name="Prompt">되돌리지 못했을 때 사용자에게 물어볼 글</param>
public sealed record Recovery(RecoveryKind Kind, Prompt? Prompt = null);

/// <summary>기본 로그인을 쓰고 있는 프로그램</summary>
/// <param name="Names">사용자에게 보일 이름</param>
/// <param name="Ids">하나하나를 가리키는 값</param>
public sealed record RunningPrograms(IReadOnlyList<string> Names, IReadOnlyList<string> Ids);

internal sealed record WebOrganizationsAnswer(IReadOnlyList<Owner> Organizations, WebLoginRefusal? Refusal = null);

/// <summary>웹 로그인의 주인을 확인하지 못한 까닭. 글은 core/src/web_login.rs에 있다.</summary>
public sealed record WebLoginRefusal(string Reason, string Message);

// 파일도 서버도 쓰지 않는 계산

/// <param name="Step">core/src/prompts.rs의 SignInStep</param>
internal sealed record SignInLine(Service Service, string? Name, string Step, string? Problem);

/// <summary>계정 표의 로그인 줄에 보일 글</summary>
public sealed record SignInText(string Title, string Detail);

internal sealed record Removal(Service Service, string Name, IReadOnlyList<LoginKind> Logins, IReadOnlyList<string> Sharing);

[JsonPolymorphic(TypeDiscriminatorPropertyName = "kind")]
[JsonDerivedType(typeof(Accounts), "accounts")]
[JsonDerivedType(typeof(Arrange), "arrange")]
[JsonDerivedType(typeof(AcceptLogin), "accept_login")]
[JsonDerivedType(typeof(NewSignInText), "sign_in_text")]
[JsonDerivedType(typeof(RemovalPrompt), "removal_prompt")]
[JsonDerivedType(typeof(ResetPrompt), "reset_prompt")]
[JsonDerivedType(typeof(ResetAnywayPrompt), "reset_anyway_prompt")]
[JsonDerivedType(typeof(Screen), "screen")]
[JsonDerivedType(typeof(NewAlerts), "alerts")]
[JsonDerivedType(typeof(AllSettings), "settings")]
[JsonDerivedType(typeof(SetSetting), "set_setting")]
internal abstract record Question
{
    internal sealed record Accounts(IReadOnlyDictionary<string, IReadOnlyList<Found>> Found, AccountSettings Settings) : Question;

    internal sealed record Arrange(AccountSettings Settings, Service Service, IReadOnlyList<string> Ids) : Question;

    internal sealed record AcceptLogin(NewLogin Login) : Question;

    internal sealed record NewSignInText(SignInLine Line) : Question;

    internal sealed record RemovalPrompt(Removal Removal) : Question;

    internal sealed record ResetPrompt(IReadOnlyList<string> Codex) : Question;

    internal sealed record ResetAnywayPrompt(IReadOnlyList<string> SignedIn) : Question;

    internal sealed record Screen(Situation Situation, ScreenStyle Style, DateTimeOffset Now) : Question;

    internal sealed record AllSettings(JsonNode Preferences, IReadOnlyDictionary<string, bool> System) : Question;

    internal sealed record SetSetting(JsonNode Preferences, IReadOnlyDictionary<string, bool> System, string Key, string Value) : Question;

    internal sealed record NewAlerts(
        Service Service, IReadOnlyList<Limit> Limits, DateTimeOffset FetchedAt,
        IReadOnlyDictionary<string, AlertMemory> Memory, AlertChoice Choice) : Question;
}

// Rust가 앱에 맡기는 일

[JsonConverter(typeof(SnakeCaseEnumConverter<HostRequestKind>))]
internal enum HostRequestKind
{
    Accounts, Http, ClaudeToken, RefreshClaudeLogin, ClaudeSession, ClaudeVersion, CodexCommand,
    AntigravityInstallation, RunAntigravity, SwitchRecord, SaveSwitchRecord, ClaudePlace, ReadSecret, WriteSecret, CodexPrograms,
    EndCodexPrograms, SignInProgram, OpenApp,
}

internal sealed record HostRequest(
    HostRequestKind Kind, HttpQuery? Request = null, Login? Login = null, IReadOnlyList<string>? Arguments = null,
    double TimeoutSeconds = 0, string? StopsAt = null, string? Text = null, Service? Service = null, IReadOnlyList<string>? Ids = null);

internal sealed record HostReply<T>(T? Value = default, Problem? Problem = null);

[JsonSourceGenerationOptions(
    PropertyNamingPolicy = JsonKnownNamingPolicy.SnakeCaseLower, Converters = [typeof(UnixTimeConverter)],
    DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull)]
[JsonSerializable(typeof(Call))]
[JsonSerializable(typeof(Answer))]
[JsonSerializable(typeof(Contents))]
[JsonSerializable(typeof(CheckPlan))]
[JsonSerializable(typeof(Dictionary<string, ServiceIssue?>))]
[JsonSerializable(typeof(Dictionary<string, IReadOnlyDictionary<string, AlertMemory>>))]
[JsonSerializable(typeof(WebOrganizationsAnswer))]
[JsonSerializable(typeof(Question))]
[JsonSerializable(typeof(AccountListing))]
[JsonSerializable(typeof(AccountSettings))]
[JsonSerializable(typeof(Acceptance))]
[JsonSerializable(typeof(SignInText))]
[JsonSerializable(typeof(IReadOnlyList<AccountRow>))]
[JsonSerializable(typeof(Alerts))]
[JsonSerializable(typeof(IReadOnlyList<string>))]
[JsonSerializable(typeof(HostRequest))]
[JsonSerializable(typeof(HostReply<IReadOnlyList<Account>>))]
[JsonSerializable(typeof(HostReply<HttpAnswer>))]
[JsonSerializable(typeof(HostReply<AccessToken>))]
[JsonSerializable(typeof(HostReply<string>))]
[JsonSerializable(typeof(HostReply<CliProgram>))]
[JsonSerializable(typeof(HostReply<ClaudePlace>))]
[JsonSerializable(typeof(HostReply<RunningPrograms>))]
[JsonSerializable(typeof(HostReply<bool>))]
[JsonSerializable(typeof(SwitchAnswer))]
[JsonSerializable(typeof(Prompt))]
[JsonSerializable(typeof(Recovery))]
[JsonSerializable(typeof(NextSignInStage))]
[JsonSerializable(typeof(DetailedLog))]
[JsonSerializable(typeof(IReadOnlyList<AppRequest>))]
[JsonSerializable(typeof(SettingChange))]
[JsonSerializable(typeof(JsonNode))]
[JsonSerializable(typeof(SignInOutcome))]
[JsonSerializable(typeof(bool))]
internal sealed partial class CoreJson : JsonSerializerContext;
