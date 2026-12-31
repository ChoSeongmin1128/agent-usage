using System.Text.Json;

namespace AgentUsage;

/// <summary>남은 양이 줄거나 초기화되면 알린다. 무엇을 알릴지는 Rust가 정하고 앱은 기억을 맡아 둔다.</summary>
public sealed class UsageAlerts(string file, Action<string, string> deliver)
{
    private readonly Dictionary<string, IReadOnlyDictionary<string, AlertMemory>> memory = Read(file);

    public void Read(Account account, Reading reading, AlertChoice choice)
    {
        var known = memory.GetValueOrDefault(account.Id) ?? new Dictionary<string, AlertMemory>();
        if (UsageRules.Alerts(account.Service, reading, known, choice) is not { } found) return;
        var isChanged = found.Memory.Count != known.Count || found.Memory.Any(item => known.GetValueOrDefault(item.Key) != item.Value);
        if (isChanged)
        {
            memory[account.Id] = found.Memory;
            AtomicFile.Write(file, JsonSerializer.Serialize(memory, CoreJson.Default.DictionaryStringIReadOnlyDictionaryStringAlertMemory));
        }
        if (found.Lines.Count > 0) deliver($"{account.Service.DisplayName()} {account.Name}", string.Join('\n', found.Lines));
    }

    private static Dictionary<string, IReadOnlyDictionary<string, AlertMemory>> Read(string file)
    {
        try
        {
            return JsonFile.Read(file)?.Deserialize(CoreJson.Default.DictionaryStringIReadOnlyDictionaryStringAlertMemory) ?? [];
        }
        catch (JsonException)
        {
            return [];
        }
    }
}
