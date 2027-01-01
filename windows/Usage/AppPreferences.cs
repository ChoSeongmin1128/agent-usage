using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.Json.Serialization;

namespace AgentUsage;

[JsonConverter(typeof(SnakeCaseEnumConverter<BarShape>))]
public enum BarShape { Ring, Battery, Bar, Number }

[JsonConverter(typeof(SnakeCaseEnumConverter<PopoverPreset>))]
public enum PopoverPreset { Compact, Regular, Continuous, Table, Ring, Strip }

/// <summary>사용자가 고른 표시 방식. 서비스와 계정을 가리지 않고 똑같이 적용한다.</summary>
public sealed record AppPreferences
{
    /// <summary>작업 표시줄에 남은 양을 보인다. 끄면 트레이 아이콘만 남는다.</summary>
    public bool ShowsBar { get; init; } = true;
    public BarShape BarShape { get; init; } = BarShape.Ring;
    public BarLimits BarLimits { get; init; } = BarLimits.FiveHour;
    public bool ShowsServiceIconsInBar { get; init; } = true;
    public bool ShowsResetInBar { get; init; } = true;
    public bool ShowsResetCreditsInBar { get; init; } = true;
    /// <summary>고르지 않은 계정을 작은 막대로 보인다.</summary>
    public bool ShowsOtherAccountsInBar { get; init; }

    /// <summary>처음 켠 사람에게는 <see cref="PreferenceStore.Open"/>이 한 표를 고른다. 이 값은 한 번도 고르지 않고 쓰던 사람의 것이라 바꾸지 않는다.</summary>
    public PopoverPreset PopoverPreset { get; init; } = PopoverPreset.Compact;
    public IReadOnlyList<ScreenItem> PopoverItems { get; init; } = Enum.GetValues<ScreenItem>();

    public Measure Measure { get; init; } = Measure.Remaining;
    public ResetTime ResetTime { get; init; } = ResetTime.Hour24;

    /// <summary>남은 양이 이만큼 줄면 알린다.</summary>
    public IReadOnlyList<int> AlertsAtRemaining { get; init; } = [20, 10];
    public bool AlertsOnReset { get; init; }
    public IReadOnlyList<Service> AlertServices { get; init; } = Enum.GetValues<Service>();
    public IReadOnlyList<ScreenItem> AlertItems { get; init; } = [ScreenItem.FiveHour, ScreenItem.Weekly];

    /// <summary>띄워 두는 창의 불투명도(%)</summary>
    [JsonPropertyName("pinned_opacity")]
    public int DetachedOpacity { get; init; } = 100;

    internal JsonNode ToJson() => JsonSerializer.SerializeToNode(this, AppPreferencesJson.Default.AppPreferences)!;

    internal static AppPreferences? From(JsonNode json) => json.Deserialize(AppPreferencesJson.Default.AppPreferences);

    [JsonIgnore]
    public ScreenStyle Style => new(Measure, ResetTime, BarLimits, PopoverItems, ShowsResetCreditsInBar);
    [JsonIgnore]
    public AlertChoice Alerts => new(AlertsAtRemaining, AlertsOnReset, ResetTime, Measure, AlertServices, AlertItems);
}

/// <summary>JSON 파일 하나에 담는 값. 모르는 값이나 빠진 항목은 기본값으로 읽어, 항목 하나 때문에 전체가 초기화되지 않게 한다.</summary>
public sealed class PreferenceStore(string file)
{
    public AppPreferences Current { get; private set; } = Read(file);

    public event Action? Changed;

    /// <summary>앱이 켜질 때 다른 것이 폴더를 만들기 전에 부른다. 폴더가 없으면 처음 켠 것이다.</summary>
    public static PreferenceStore Open(AppPaths paths)
    {
        var isNew = !Directory.Exists(paths.Data);
        var store = new PreferenceStore(paths.Preferences);
        if (!isNew) return store;
        try
        {
            store.Change(preferences => preferences with { PopoverPreset = PopoverPreset.Table });
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException)
        {
        }
        return store;
    }

    public void Change(Func<AppPreferences, AppPreferences> change)
    {
        var (previous, next) = (Text(Current), change(Current));
        if (Text(next) == previous) return;
        // 쓰지 못하면 바꾸지 않은 것으로 두어 같은 값으로 다시 해 볼 수 있게 한다.
        AtomicFile.Write(file, Text(next));
        Current = next;
        Changed?.Invoke();
    }

    private static AppPreferences Read(string file)
    {
        if (JsonFile.Read(file) is not { } stored) return new();
        var defaults = JsonSerializer.SerializeToElement(new AppPreferences(), AppPreferencesJson.Default.AppPreferences);
        var known = new Dictionary<string, JsonElement>();
        foreach (var item in defaults.EnumerateObject())
        {
            known[item.Name] = item.Value;
            if (!stored.TryGetProperty(item.Name, out var value)) continue;
            // 이 항목만 바꿔 읽히는지 본다.
            var trial = JsonSerializer.Serialize(new Dictionary<string, JsonElement> { [item.Name] = value }, AppPreferencesJson.Default.DictionaryStringJsonElement);
            try
            {
                if (JsonSerializer.Deserialize(trial, AppPreferencesJson.Default.AppPreferences) is not null) known[item.Name] = value;
            }
            catch (JsonException)
            {
            }
        }
        var text = JsonSerializer.Serialize(known, AppPreferencesJson.Default.DictionaryStringJsonElement);
        return JsonSerializer.Deserialize(text, AppPreferencesJson.Default.AppPreferences) ?? new();
    }

    private static string Text(AppPreferences preferences) =>
        JsonSerializer.Serialize(preferences, AppPreferencesJson.Default.AppPreferences);
}

[JsonSourceGenerationOptions(PropertyNamingPolicy = JsonKnownNamingPolicy.SnakeCaseLower, RespectNullableAnnotations = true)]
[JsonSerializable(typeof(AppPreferences))]
[JsonSerializable(typeof(Dictionary<string, JsonElement>))]
internal sealed partial class AppPreferencesJson : JsonSerializerContext;
