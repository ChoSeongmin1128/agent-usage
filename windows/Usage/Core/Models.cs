using System.Text.Json;
using System.Text.Json.Serialization;

namespace AgentUsage;

// Rust 조회 코드와 주고받는 값. 이름과 뜻은 core/src의 같은 구조체를 따른다.

[JsonConverter(typeof(SnakeCaseEnumConverter<Service>))]
public enum Service { Claude, Codex, Antigravity }

[JsonConverter(typeof(SnakeCaseEnumConverter<LoginKind>))]
public enum LoginKind { Default, Folder, Managed, Web }

/// <param name="Reference">폴더 경로나 웹 로그인 식별자</param>
public sealed record Login(LoginKind Kind, string Reference);

public sealed record Owner(
    string? AccountId = null, string? OrganizationId = null, string? Email = null, string? OrganizationName = null);

/// <param name="BriefName">좁은 곳에 쓸 이름. Name과 같으면 null이다.</param>
public sealed record Account(string Id, Service Service, string Name, Owner Owner, IReadOnlyList<Login> Logins, string? BriefName = null)
{
    /// <summary>팝오버에 쓰는 이름</summary>
    [JsonIgnore]
    public string ShownName => BriefName ?? Name;

    /// <summary>화면에 쓴 이름과, 거기서 빠진 이메일과 서버가 준 조직 이름. 이름이 이메일이면 그것뿐이다.</summary>
    [JsonIgnore]
    public IReadOnlyList<string> FullNames
    {
        get
        {
            if (ShownName == Owner.Email) return [ShownName];
            var (email, organization) = (Owner.Email ?? "", Owner.OrganizationName?.Trim() ?? "");
            // Claude의 개인 조직은 이름에 이메일이 들어 있다.
            if (organization.Contains(email, StringComparison.OrdinalIgnoreCase)) email = "";
            return [ShownName, .. new[] { email, organization }.Where(name => !ShownName.Contains(name, StringComparison.OrdinalIgnoreCase))];
        }
    }
}

/// <param name="IsBase">화면의 5시간, 주간 칸에 나올 한도. AGY는 Gemini 묶음이다.</param>
public sealed record Limit(
    string Id, string Title, string ShortTitle, bool IsBase, long? PeriodSeconds, double? UsedPercent,
    DateTimeOffset? ResetsAt, bool IsIdentifiable);

/// <param name="Kinds">다시 채우는 한도마다 하나씩</param>
public sealed record ResetCredits(int Count, DateTimeOffset? ExpiresAt, DateTimeOffset ObservedAt, IReadOnlyList<CreditKind>? Kinds = null);

public sealed record CreditKind(string Scope, int Count, DateTimeOffset? ExpiresAt);

public sealed record ExtraUsage(
    bool IsEnabled, double Used, double? Limit, bool IsDepleted, string Currency, int DecimalPlaces);

public sealed record Credits(bool HasCredits, bool IsUnlimited, double? Balance);

/// <param name="Restriction">서버가 알려 준 계정 전체의 제한 이유</param>
public sealed record Reading(
    IReadOnlyList<Limit> Limits, string? Plan, ResetCredits? ResetCredits, ExtraUsage? ExtraUsage, Credits? Credits,
    string? Restriction, DateTimeOffset FetchedAt);

[JsonConverter(typeof(SnakeCaseEnumConverter<Problem>))]
public enum Problem
{
    LoginExpired, RefreshRequired, NeedsPermission, ExecutableNotFound, ExecutableRejected, UnsupportedVersion,
    ReportDisabled, ReportFailed, AccountChanged, Unavailable,
}

/// <summary>계정 하나의 마지막 조회. 실패해도 마지막으로 읽은 값은 남는다.</summary>
public sealed record UsageRecord(
    Reading? Reading = null, DateTimeOffset? AttemptedAt = null, int Failures = 0, Problem? Problem = null);

[JsonConverter(typeof(SnakeCaseEnumConverter<OutcomeKind>))]
public enum OutcomeKind { Fetched, Recent, Blocked, Failed, Busy }

public sealed record Outcome(OutcomeKind Kind, DateTimeOffset? Until = null, Problem? Problem = null);

public sealed record Answer(Account Account, UsageRecord Record, Outcome Outcome);

/// <summary>앱과 명령줄이 함께 쓰는 기록</summary>
/// <param name="MenuBar">서비스마다 작업 표시줄에 보일 계정</param>
public sealed record Contents(IReadOnlyDictionary<string, UsageRecord> Records, IReadOnlyDictionary<string, string> MenuBar)
{
    public static readonly Contents Empty = new(new Dictionary<string, UsageRecord>(), new Dictionary<string, string>());
}

/// <param name="BlockedUntil">서버가 이 계정을 묻지 말라고 한 시각</param>
public sealed record NextCheck(DateTimeOffset At, DateTimeOffset? BlockedUntil);

/// <param name="WakeAt">다음에 깨어나 물을 시각. 모두 묻고 있으면 null이다.</param>
public sealed record CheckPlan(IReadOnlyDictionary<string, NextCheck> Checks, DateTimeOffset? WakeAt)
{
    internal static readonly CheckPlan Empty = new(new Dictionary<string, NextCheck>(), null);
}

/// <summary>다음 조회 시각을 정하는 데 쓰는, 사용자가 쓰는 모습</summary>
/// <param name="ActiveAt">서비스의 세션 파일이 마지막으로 바뀐 시각</param>
/// <param name="AskedAt">이 앱이 계정마다 마지막으로 물은 시각</param>
/// <param name="Busy">지금 묻고 있는 계정</param>
public sealed record Attention(
    bool IsPopoverOpen, DateTimeOffset? PopoverOpenedAt, IReadOnlyDictionary<string, DateTimeOffset> ActiveAt,
    IReadOnlyDictionary<string, DateTimeOffset> AskedAt, IReadOnlyCollection<string> Busy);

/// <summary>한도 하나를 어디까지 알렸는지. 앱은 맡아 두었다가 다음에 다시 넘기기만 한다.</summary>
/// <param name="Item">5시간, 주간, 모델별 가운데 무엇인지</param>
public sealed record AlertMemory(double UsedPercent, DateTimeOffset? ResetsAt, long? AlertedAt, string? Title, ScreenItem? Item = null);

/// <summary>알릴 글과 다음에 다시 넘길 기억</summary>
public sealed record Alerts(IReadOnlyList<string> Lines, IReadOnlyDictionary<string, AlertMemory> Memory);

/// <summary>사용자가 받겠다고 고른 알림</summary>
/// <param name="Services">null이면 모두 알린다.</param>
public sealed record AlertChoice(
    IReadOnlyList<int> AtRemaining, bool OnReset, ResetTime ResetTime, Measure Measure = Measure.Remaining,
    IReadOnlyList<Service>? Services = null, IReadOnlyList<ScreenItem>? Items = null)
{
    /// <summary>받을 알림이 하나라도 있는지</summary>
    [JsonIgnore]
    public bool WantsAny => (AtRemaining.Count > 0 || OnReset) && Services is not { Count: 0 } && Items is not { Count: 0 };
}

/// <summary>찾은 로그인 하나와 그 주인</summary>
public sealed record Found(Login Login, Owner Owner);

/// <summary>방금 한 로그인. 뜻은 core/src/accounts.rs의 NewLogin에 있다.</summary>
public sealed record NewLogin(IReadOnlyList<Owner> Owners, Account? Expected)
{
    public IReadOnlyList<Account> Shown { get; init; } = [];
    public IReadOnlyDictionary<string, Problem> Problems { get; init; } = new Dictionary<string, Problem>();
}

public sealed record Acceptance(Owner? Owner, string? Refusal);

/// <summary>기본 로그인을 바꿀 때 맞바꿀 두 로그인. 계정 목록에서 받은 것을 그대로 돌려준다.</summary>
public sealed record Exchange(Service Service, Found Current, Found Chosen);

/// <summary>Claude Code 로그인 한 벌이 있는 곳</summary>
/// <param name="Profile">.claude.json</param>
public sealed record ClaudePlace(string Folder, string Profile, CredentialPlace Credential);

public sealed record CredentialPlace(string Kind, string Path);

/// <summary>사용자가 계정에 정한 것</summary>
/// <param name="Hidden">숨긴 계정의 식별자. 로그인이 없는 서비스를 숨기면 서비스 이름이 들어간다.</param>
/// <param name="DisplayOrder">서비스마다 사용자가 정한 순서</param>
/// <param name="SeenOrder">처음 본 순서</param>
/// <param name="SwitchedTo">앱이 기본 로그인으로 바꾼 계정. 나중에 다른 프로그램이 되돌리면 알린다.</param>
public sealed record AccountSettings(
    IReadOnlyDictionary<string, string> Aliases, IReadOnlyList<string> Hidden,
    IReadOnlyDictionary<string, IReadOnlyList<string>> DisplayOrder, IReadOnlyList<string> SeenOrder,
    IReadOnlyDictionary<string, Owner>? SwitchedTo = null)
{
    public static readonly AccountSettings Empty = new(
        new Dictionary<string, string>(), [], new Dictionary<string, IReadOnlyList<string>>(), []);
}

/// <param name="Exchange">기본 로그인으로 바꿀 수 있는 계정에만 있다.</param>
public sealed record AccountEntry(Account Account, bool IsShown, Exchange? Exchange = null);

/// <summary>찾은 로그인이 하나도 없는 서비스</summary>
public sealed record MissingService(Service Service, bool IsShown);

/// <param name="Renamed">주인을 모를 때의 식별자에서 지금 식별자로</param>
/// <param name="Reverted">앱이 바꾼 기본 로그인을 다른 프로그램이 바꿨을 때 알릴 글</param>
public sealed record AccountListing(
    IReadOnlyList<AccountEntry> Entries, IReadOnlyList<MissingService> Missing, AccountSettings Settings,
    IReadOnlyDictionary<string, string> Renamed, IReadOnlyList<string> Reverted);

public sealed record HttpQuery(string Url, IReadOnlyList<IReadOnlyList<string>> Headers, double TimeoutSeconds);

public sealed record HttpAnswer(int Status, string? RetryAfter, string Body);

/// <param name="Revision">같은 로그인인지 견주는 값</param>
public sealed record AccessToken(string Value, bool IsExpired, string Revision);

/// <param name="Environment">자식에게 넘길 환경 변수 전부. CODEX_HOME은 Rust가 로그인마다 더한다.</param>
public sealed record CliProgram(string Path, IReadOnlyDictionary<string, string> Environment);

public sealed class SnakeCaseEnumConverter<T>() : JsonStringEnumConverter<T>(JsonNamingPolicy.SnakeCaseLower)
    where T : struct, Enum;

/// <summary>Rust는 시각을 1970년부터 센 초로 적는다.</summary>
public sealed class UnixTimeConverter : JsonConverter<DateTimeOffset>
{
    public override DateTimeOffset Read(ref Utf8JsonReader reader, Type type, JsonSerializerOptions options) =>
        DateTimeOffset.UnixEpoch.AddSeconds(reader.GetDouble());

    public override void Write(Utf8JsonWriter writer, DateTimeOffset value, JsonSerializerOptions options) =>
        writer.WriteNumberValue((value - DateTimeOffset.UnixEpoch).TotalSeconds);
}
