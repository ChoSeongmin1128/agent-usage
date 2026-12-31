using System.Text.Json;
using System.Text.Json.Serialization;

namespace AgentUsage;

/// <summary>사용자가 정한 계정 표시 방식. 로그인 자체는 각 제품의 폴더에 있다.</summary>
/// <param name="Folders">서비스마다 사용자가 추가한 CLI 폴더</param>
public sealed record AccountPreferences(AccountSettings Settings, IReadOnlyDictionary<string, IReadOnlyList<string>> Folders)
{
    public static readonly AccountPreferences Empty = new(
        AccountSettings.Empty, new Dictionary<string, IReadOnlyList<string>>());
}

/// <summary>앱과 명령줄이 같은 파일을 읽으므로 늘 새로 읽는다.</summary>
public sealed class AccountPreferenceStore(string file)
{
    private static readonly Lock Gate = new();

    public AccountPreferences Current
    {
        get
        {
            if (JsonFile.Read(file) is not { } stored) return AccountPreferences.Empty;
            return new AccountPreferences(
                Read(stored, "settings", PreferencesJson.Default.AccountSettings) ?? AccountPreferences.Empty.Settings,
                Read(stored, "folders", PreferencesJson.Default.IReadOnlyDictionaryStringIReadOnlyListString)
                    ?? AccountPreferences.Empty.Folders);
        }
    }

    public void Change(Func<AccountPreferences, AccountPreferences> change)
    {
        lock (Gate)
        {
            var previous = Current;
            var text = Text(change(previous));
            if (text == Text(previous)) return;
            AtomicFile.Write(file, text);
        }
    }

    /// <summary>항목 하나를 읽지 못해도 나머지는 읽는다.</summary>
    private static T? Read<T>(JsonElement stored, string name, System.Text.Json.Serialization.Metadata.JsonTypeInfo<T> type)
    {
        try
        {
            return stored.TryGetProperty(name, out var value) ? value.Deserialize(type) : default;
        }
        catch (JsonException)
        {
            return default;
        }
    }

    private static string Text(AccountPreferences preferences) =>
        JsonSerializer.Serialize(preferences, PreferencesJson.Default.AccountPreferences);
}

[JsonSourceGenerationOptions(PropertyNamingPolicy = JsonKnownNamingPolicy.SnakeCaseLower, RespectNullableAnnotations = true)]
[JsonSerializable(typeof(AccountPreferences))]
internal sealed partial class PreferencesJson : JsonSerializerContext;
