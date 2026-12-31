using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.Json.Serialization.Metadata;

namespace AgentUsage;

/// <summary>맥과 윈도우가 함께 쓰는 Rust 계산. 파일도 서버도 쓰지 않아 화면 스레드에서 바로 부른다.</summary>
public static class UsageRules
{
    /// <summary>찾은 로그인으로 계정 목록을 만든다. 같은 계정을 합치고, 이름을 정하고, 사용자가 정한 순서로 놓는다.</summary>
    public static AccountListing Accounts(IReadOnlyDictionary<string, IReadOnlyList<Found>> found, AccountSettings settings) =>
        Ask(new Question.Accounts(found, settings), CoreJson.Default.AccountListing)
        ?? new AccountListing([], [], settings, new Dictionary<string, string>(), []);

    /// <summary>보이는 계정의 순서를 바꾼 설정</summary>
    public static AccountSettings Arrange(AccountSettings settings, Service service, IReadOnlyList<string> ids) =>
        Ask(new Question.Arrange(settings, service, ids), CoreJson.Default.AccountSettings) ?? settings;

    /// <summary>방금 한 로그인을 받아들일지. 받아들이면 쓸 주인, 아니면 보여 줄 글이 담긴다.</summary>
    public static Acceptance Accept(NewLogin login) =>
        Ask(new Question.AcceptLogin(login), CoreJson.Default.Acceptance) ?? new(null, Say("로그인한 계정을 확인하지 못했습니다.", "Couldn't verify the account you signed in to."));

    /// <summary>계정 표의 로그인 줄에 보일 글</summary>
    /// <param name="name">다시 로그인하는 계정의 이름. 새 계정이면 null이다.</param>
    public static SignInText SignInText(LoginLine line, string? name)
    {
        var step = line switch
        {
            { Step: LoginStep.Choosing } => "choosing",
            { Step: LoginStep.Starting } => "starting",
            { Step: LoginStep.Installing } => "installing",
            { Step: LoginStep.Checking } => "checking",
            { Step: LoginStep.Failed } => "failed",
            { IsOpen: false } => "ready",
            { NeedsCode: true } => "code",
            _ => "browser",
        };
        return Ask(new Question.NewSignInText(new(line.Service, name, step, line.Problem)), CoreJson.Default.SignInText)
            ?? new(name ?? line.Service.DisplayName(), line.Problem ?? "");
    }

    /// <summary>로그인을 지우기 전에 물을 글</summary>
    /// <param name="sharing">같은 웹 로그인으로 보던 다른 계정의 이름</param>
    public static Prompt? RemovalPrompt(Account account, IReadOnlyList<LoginKind> logins, IReadOnlyList<string> sharing) =>
        Ask(new Question.RemovalPrompt(new(account.Service, account.Name, logins, sharing)), CoreJson.Default.Prompt);

    /// <summary>모두 지우기 전에 물을 글</summary>
    /// <param name="codex">이 앱의 폴더에 로그인이 있는 Codex 계정의 이름</param>
    public static Prompt? ResetPrompt(IReadOnlyList<string> codex) => Ask(new Question.ResetPrompt(codex), CoreJson.Default.Prompt);

    /// <summary>로그아웃하지 못한 계정이 있어도 지울지 물을 글</summary>
    public static Prompt? ResetAnywayPrompt(IReadOnlyList<string> signedIn) => Ask(new Question.ResetAnywayPrompt(signedIn), CoreJson.Default.Prompt);

    /// <summary>화면에 그대로 옮길 값</summary>
    public static IReadOnlyList<AccountRow> Rows(Situation situation, ScreenStyle style, DateTimeOffset now) =>
        Ask(new Question.Screen(situation, style, now), CoreJson.Default.IReadOnlyListAccountRow) ?? [];

    /// <summary>새로 읽은 값에서 알릴 글과 다음에 다시 넘길 기억</summary>
    public static Alerts? Alerts(
        Service service, Reading reading, IReadOnlyDictionary<string, AlertMemory> memory, AlertChoice choice) =>
        Ask(new Question.NewAlerts(service, reading.Limits, reading.FetchedAt, memory, choice), CoreJson.Default.Alerts);

    /// <summary>명령이 보여 줄 설정과 고를 수 있는 값</summary>
    /// <param name="system">윈도우가 맡은 설정의 지금 값</param>
    public static JsonNode? Settings(AppPreferences preferences, IReadOnlyDictionary<string, bool> system) =>
        Ask(new Question.AllSettings(preferences.ToJson(), system), CoreJson.Default.JsonNode);

    public static SettingChange? Setting(string key, string value, AppPreferences preferences, IReadOnlyDictionary<string, bool> system) =>
        Ask(new Question.SetSetting(preferences.ToJson(), system, key, value), CoreJson.Default.SettingChange);

    private static unsafe T? Ask<T>(Question question, JsonTypeInfo<T> type) =>
        Native.Take(Native.agentusage_compute(JsonSerializer.Serialize(question, CoreJson.Default.Question)), type);
}
