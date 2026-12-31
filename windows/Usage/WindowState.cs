using System.Text.Json;
using System.Text.Json.Serialization;

namespace AgentUsage;

/// <summary>앱이 저절로 기억하는 창의 모습</summary>
/// <param name="IsDetached">팝오버를 작업 표시줄에서 떼어 냄. 닫기 전까지 그 자리에 늘 떠 있다.</param>
/// <param name="IsOpen">떼어 낸 채로 앱이 끝남. 다시 켜면 그 자리에 다시 띄운다.</param>
/// <param name="X">떼어 낸 창의 자리</param>
/// <param name="IsWelcomed">처음 켠 뒤 팝오버를 한 번 닫음</param>
public sealed record WindowState(
    [property: JsonPropertyName("is_pinned")] bool IsDetached = false, bool IsOpen = false, int? X = null, int? Y = null, Service Service = Service.Claude, bool IsWelcomed = false);

public sealed class WindowStateStore(string file)
{
    private bool isSaved = true;

    public WindowState Current { get; private set; } = Read(file);

    /// <summary>파일에 쓰지 못해도 창은 바뀐 대로 두고, 다음에 바꿀 때 다시 쓴다.</summary>
    public void Change(Func<WindowState, WindowState> change)
    {
        var next = change(Current);
        if (next == Current && isSaved) return;
        (Current, isSaved) = (next, false);
        try
        {
            AtomicFile.Write(file, JsonSerializer.Serialize(next, WindowStateJson.Default.WindowState));
            isSaved = true;
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException)
        {
        }
    }

    private static WindowState Read(string file)
    {
        try
        {
            return JsonFile.Read(file)?.Deserialize(WindowStateJson.Default.WindowState) ?? new();
        }
        catch (JsonException)
        {
            return new();
        }
    }
}

[JsonSourceGenerationOptions(PropertyNamingPolicy = JsonKnownNamingPolicy.SnakeCaseLower)]
[JsonSerializable(typeof(WindowState))]
internal sealed partial class WindowStateJson : JsonSerializerContext;
