using System.Text.Json;

namespace AgentUsage;

/// <summary>다른 프로그램이 쓰는 JSON 파일. 읽지 못하면 null이다.</summary>
internal static class JsonFile
{
    internal static JsonElement? Read(string path)
    {
        try
        {
            // 쓰는 중인 프로그램을 막지 않는다.
            using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            using var document = JsonDocument.Parse(stream);
            return document.RootElement.ValueKind == JsonValueKind.Object ? document.RootElement.Clone() : null;
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException or JsonException)
        {
            return null;
        }
    }

    internal static JsonElement? Parse(string text)
    {
        try
        {
            using var document = JsonDocument.Parse(text);
            return document.RootElement.Clone();
        }
        catch (JsonException)
        {
            return null;
        }
    }

    /// <summary>빈 글자는 없는 것으로 본다.</summary>
    internal static string? Text(this JsonElement element, string name) =>
        element.TryGetProperty(name, out var value) && value.ValueKind == JsonValueKind.String
        && value.GetString()?.Trim() is { Length: > 0 } text ? text : null;
}

/// <summary>쓰다가 끊겨도 앞의 내용이 남게 새 파일을 만들어 바꾼다.</summary>
internal static class AtomicFile
{
    internal static void Write(string file, string text) => Write(file, new System.Text.UTF8Encoding(false).GetBytes(text));

    internal static void Write(string file, byte[] data)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(file)!);
        var temporary = file + ".new";
        using (var stream = File.Create(temporary))
        {
            stream.Write(data);
            stream.Flush(flushToDisk: true);
        }
        // 백신이나 다른 프로그램이 잠깐 붙들고 있으면 바꾸지 못한다. core/src/files.rs도 0.2초 동안 다시 해 본다.
        for (var tries = 1; ; tries++)
        {
            try
            {
                File.Move(temporary, file, overwrite: true);
                return;
            }
            catch (Exception exception) when (tries < 10 && exception is (IOException or UnauthorizedAccessException))
            {
                Thread.Sleep(20);
            }
        }
    }
}
