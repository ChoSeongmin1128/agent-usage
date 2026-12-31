using System.Globalization;

namespace AgentUsage;

/// <summary>화면과 명령에 쓰는 글. 두 언어를 쓰는 자리에 나란히 적는다. 시스템이 한국어면 한국어, 그 밖에는 영어다.</summary>
public static class Words
{
#if DEBUG
    private static readonly string? chosen = Environment.GetEnvironmentVariable("AGENTUSAGE_LANGUAGE");
#else
    private const string? chosen = null;
#endif

    public static bool IsEnglish { get; } = (chosen ?? CultureInfo.CurrentUICulture.TwoLetterISOLanguageName) != "ko";

    public static string Say(string korean, string english) => IsEnglish ? english : korean;
}
