using System.Text.Json.Serialization;

namespace AgentUsage;

// 화면에 그대로 옮길 값. 계산은 core/src/screen.rs가 하고 앱은 모양과 색만 정한다.

[JsonConverter(typeof(SnakeCaseEnumConverter<Measure>))]
public enum Measure { Remaining, Used }

[JsonConverter(typeof(SnakeCaseEnumConverter<ResetTime>))]
public enum ResetTime
{
    [JsonStringEnumMemberName("hour24")] Hour24,
    [JsonStringEnumMemberName("hour12")] Hour12,
    Remaining,
}

/// <summary>작업 표시줄에 보일 기본 한도</summary>
[JsonConverter(typeof(SnakeCaseEnumConverter<BarLimits>))]
public enum BarLimits { FiveHour, Weekly, Both }

[JsonConverter(typeof(SnakeCaseEnumConverter<ScreenItem>))]
public enum ScreenItem { FiveHour, Weekly, Models, ResetCredits }

/// <summary>사용자가 고른 표시 방식</summary>
/// <param name="BarCredits">작업 표시줄에 초기화권 수를 보인다.</param>
public sealed record ScreenStyle(
    Measure Measure, ResetTime ResetTime, BarLimits BarLimits, IReadOnlyList<ScreenItem> Items, bool BarCredits = false);

/// <summary>앱이 지금 아는 것</summary>
/// <param name="Accounts">보이는 계정. 사용자가 정한 순서다.</param>
/// <param name="Checking">묻고 있는 계정</param>
public sealed record Situation(
    IReadOnlyList<Account> Accounts, IReadOnlyDictionary<string, UsageRecord> Records,
    IReadOnlyDictionary<string, string> MenuBar, IReadOnlyDictionary<string, NextCheck> NextChecks,
    IReadOnlyCollection<string> Checking);

[JsonConverter(typeof(SnakeCaseEnumConverter<Level>))]
public enum Level { Unknown, Plenty, Caution, Warning, Critical, Exhausted }

/// <summary>한도 하나를 그리는 데 쓰는 글과 비율</summary>
/// <param name="Fill">막대를 채울 비율. 모르면 null이다.</param>
/// <param name="Pace">한도 기간이 지난 만큼의 자리</param>
/// <param name="Reason"><paramref name="Reset"/>이 없는 까닭</param>
/// <param name="Remaining">2h 16m</param>
public sealed record Gauge(
    string Id, string Title, string ShortTitle, string Number, string Percent, Level Level, double? Fill, double? Pace,
    string? Reset, string? Reason, string? Remaining)
{
    [JsonIgnore]
    public string ResetOrReason => Reset ?? Reason ?? "";
}

/// <summary>한도 아래에 한 줄씩 붙는 것. 있는 계정에만 나온다.</summary>
public sealed record Extra(string Title, string? Detail, string Value);

/// <param name="Reset">다 쓴 한도가 있으면 언제 풀리는지, 없으면 첫 한도의 초기화 시각</param>
/// <param name="IsBlocked">보이는 한도가 남아 있어도 다른 기본 한도를 다 썼거나 서버가 계정 전체를 막아서 쓸 수 없음</param>
/// <param name="Tightest">가장 먼저 막힐 한도. 다른 계정을 막대 하나로 보일 때 쓴다.</param>
/// <param name="Credits">보이기로 했고 하나라도 있을 때만 있다.</param>
public sealed record Bar(
    IReadOnlyList<Gauge> Gauges, string? Reset, bool IsBlocked, Gauge? Tightest, string Spoken, BarCredits? Credits = null);

/// <param name="Text">↺3</param>
public sealed record BarCredits(string Text, bool ExpiresSoon);

/// <summary>요약에서 이름 아래에 쓰는 한 줄</summary>
/// <param name="IsWarning">읽지 못했거나 쓸 수 없는 까닭</param>
public sealed record SummaryNote(string Text, bool IsWarning);

[JsonConverter(typeof(SnakeCaseEnumConverter<Remedy>))]
public enum Remedy { SignIn, Permit }

/// <summary>사용자가 단추를 눌러 풀 수 있는 문제</summary>
/// <param name="Title">단추에 쓰는 글</param>
public sealed record Fix(Remedy Remedy, string Title);

/// <summary>화면에 그릴 계정 하나</summary>
/// <param name="IsInMenuBar">작업 표시줄에 보이는 계정인지</param>
/// <param name="Detail">계정 목록에서 이름 아래에 쓰는 메일, 조직, 요금제나 어디서 찾은 로그인인지</param>
/// <param name="Note">이름 옆에 붙이는 상태. 지금 값이면 null이다.</param>
/// <param name="Status">계정 목록에 쓰는 상태</param>
/// <param name="NeedsConnecting">풀기 전에는 보일 값이 없어 연결할 것으로 보인다.</param>
/// <param name="StaleReason">작업 표시줄의 값이 지금 값이 아닌 까닭</param>
/// <param name="Gauges">사용자가 보이기로 한 한도</param>
/// <param name="BriefNote">모델별 한도까지 쓸 자리가 없는 모양에서 이름 옆에 쓰는 상태나 초기화권</param>
public sealed record AccountRow(
    Account Account, bool IsInMenuBar, string Detail, string? Note, string Status, bool HasProblem, Fix? Fix, bool NeedsConnecting, string? StaleReason,
    IReadOnlyList<Gauge> Gauges, IReadOnlyList<Extra> Extras, Gauge? FiveHour, Gauge? Weekly, SummaryNote? SummaryNote,
    string? TableNote, string? BriefNote, string TableSpoken, Bar Bar);

/// <summary>서비스 회사가 알린 장애</summary>
/// <param name="Stage">회사가 어디까지 했는지</param>
public sealed record ServiceIssue(string Summary, string Page, string? Stage = null)
{
    public string Line(Service service) => Stage is null ? Say($"{service.DisplayName()} 장애: {Summary}", $"{service.DisplayName()} incident: {Summary}") : Say($"{service.DisplayName()} 장애, {Stage}: {Summary}", $"{service.DisplayName()} incident ({Stage}): {Summary}");
}
