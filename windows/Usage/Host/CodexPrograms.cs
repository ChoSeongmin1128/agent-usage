using System.Diagnostics;
using System.Runtime.InteropServices;

namespace AgentUsage;

/// <summary>기본 Codex 로그인을 쓰고 있는 프로그램</summary>
/// <param name="Apps">Codex가 든 ChatGPT 앱의 프로세스</param>
/// <param name="Terminals">터미널이나 편집기에서 실행한 codex</param>
internal sealed partial record CodexPrograms(IReadOnlyList<int> Apps, IReadOnlyList<CodexPrograms.Entry> Terminals)
{
    /// <summary>스토어에서 받은 ChatGPT 앱의 패키지. 앱 안에 codex도 들어 있다.</summary>
    private const string Package = @"\OpenAI.Codex_";

    /// <param name="StartedAt">번호가 다시 쓰여도 다른 프로세스로 구분한다.</param>
    internal sealed record Entry(int Id, int Parent, string Path, long StartedAt = 0)
    {
        internal string Key => $"{Id}:{StartedAt}";
    }

    /// <summary>ChatGPT 앱은 이름으로 확인받으므로 프로세스가 바뀌어도 같은 것이다.</summary>
    private const string App = "ChatGPT";

    internal IReadOnlyList<string> Ids => [.. Apps.Count > 0 ? [App] : Array.Empty<string>(), .. Terminals.Select(terminal => terminal.Key)];

    /// <summary>이 가운데 사용자가 끝내도 된다고 확인한 것만</summary>
    internal CodexPrograms Only(IReadOnlyList<string> ids) => new(ids.Contains(App) ? Apps : [], [.. Terminals.Where(terminal => ids.Contains(terminal.Key))]);

    internal IReadOnlyList<string> Names =>
        [.. Apps.Count > 0 ? [Say("ChatGPT 앱", "ChatGPT app")] : Array.Empty<string>(), .. Terminals.Count > 0 ? [Say($"터미널의 codex {Terminals.Count}개", $"codex in the terminal ({Terminals.Count})")] : Array.Empty<string>()];

    /// <summary>이 앱이 조회하려고 띄운 codex는 뺀다. npm으로 설치했으면 cmd와 node를 거쳐 띄운다.</summary>
    internal static CodexPrograms In(IReadOnlyList<Entry> programs, int own)
    {
        var parents = programs.GroupBy(program => program.Id).ToDictionary(same => same.Key, same => same.First().Parent);
        bool IsOurs(int id)
        {
            // 번호가 다시 쓰이면 부모가 돌고 돌 수 있다.
            for (var steps = 0; steps < 8 && parents.TryGetValue(id, out var parent); steps++, id = parent)
            {
                if (parent == own) return true;
            }
            return false;
        }
        bool IsNamed(Entry program, string name) => Path.GetFileName(program.Path).Equals(name, StringComparison.OrdinalIgnoreCase);
        bool IsInPackage(Entry program) => program.Path.Contains(Package, StringComparison.OrdinalIgnoreCase);
        return new(
            [.. programs.Where(program => IsInPackage(program) && IsNamed(program, "ChatGPT.exe")).Select(program => program.Id)],
            [.. programs.Where(program => !IsInPackage(program) && IsNamed(program, "codex.exe") && !IsOurs(program.Id))]);
    }

    internal static CodexPrograms Now() => In(Running(), Environment.ProcessId);

    /// <summary>창을 닫아 보고, 그래도 남으면 끝낸다. 모두 끝났으면 참이다. 사용자가 끝내도 된다고 한 뒤에만 부른다.</summary>
    internal async Task<bool> End(TimeSpan patience)
    {
        var apps = Apps.Select(Open).OfType<Process>().ToList();
        var terminals = Terminals.Select(terminal => Open(terminal.Id)).OfType<Process>().ToList();
        foreach (var app in apps) app.CloseMainWindow();
        foreach (var terminal in terminals) Kill(terminal);
        if (!await HaveEnded(apps, patience)) apps.ForEach(Kill);
        return await HaveEnded([.. apps, .. terminals], TimeSpan.FromSeconds(5));
    }

    private static Process? Open(int id)
    {
        try
        {
            var process = Process.GetProcessById(id);
            // 손잡이를 잡아 두면 번호가 다른 프로세스에 다시 쓰이지 않는다.
            _ = process.SafeHandle;
            return process;
        }
        catch (Exception exception) when (exception is ArgumentException or InvalidOperationException or System.ComponentModel.Win32Exception)
        {
            return null;
        }
    }

    private static void Kill(Process process)
    {
        try
        {
            process.Kill();
        }
        catch (Exception exception) when (exception is InvalidOperationException or System.ComponentModel.Win32Exception)
        {
        }
    }

    private static async Task<bool> HaveEnded(IReadOnlyList<Process> processes, TimeSpan patience)
    {
        using var limit = new CancellationTokenSource(patience);
        try
        {
            await Task.WhenAll(processes.Select(process => process.WaitForExitAsync(limit.Token)));
            return true;
        }
        catch (OperationCanceledException)
        {
            return false;
        }
    }

    // 실행 중인 프로세스

    /// <summary>이름이 맞는 것만 경로를 읽는다. 다른 사용자의 것은 읽지 못해 빠진다.</summary>
    private static List<Entry> Running()
    {
        var found = new List<Entry>();
        using var snapshot = CreateToolhelp32Snapshot(SnapshotProcesses, 0);
        var entry = new ProcessEntry { Size = (uint)Marshal.SizeOf<ProcessEntry>() };
        for (var isThere = Process32FirstW(snapshot, ref entry); isThere; isThere = Process32NextW(snapshot, ref entry))
        {
            var name = entry.Name;
            var isWanted = name.Equals("codex.exe", StringComparison.OrdinalIgnoreCase) || name.Equals("ChatGPT.exe", StringComparison.OrdinalIgnoreCase);
            if (!isWanted) found.Add(new((int)entry.Id, (int)entry.Parent, name));
            else if (Read((int)entry.Id) is var (path, startedAt)) found.Add(new((int)entry.Id, (int)entry.Parent, path, startedAt));
        }
        return found;
    }

    private static (string Path, long StartedAt)? Read(int id)
    {
        try
        {
            using var process = Process.GetProcessById(id);
            return process.MainModule?.FileName is { } path ? (path, process.StartTime.ToUniversalTime().Ticks) : null;
        }
        catch (Exception exception) when (exception is ArgumentException or InvalidOperationException or System.ComponentModel.Win32Exception)
        {
            return null;
        }
    }

    private const uint SnapshotProcesses = 2;

    /// <summary>PROCESSENTRY32W</summary>
    private unsafe struct ProcessEntry
    {
        public uint Size;
        public uint Usage;
        public uint Id;
        public nuint Heap;
        public uint Module;
        public uint Threads;
        public uint Parent;
        public int Priority;
        public uint Flags;
        private fixed char name[260];

        public string Name
        {
            get
            {
                fixed (char* text = name) return new string(text);
            }
        }
    }

    [LibraryImport("kernel32")]
    private static partial Microsoft.Win32.SafeHandles.SafeFileHandle CreateToolhelp32Snapshot(uint flags, uint process);

    [LibraryImport("kernel32")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool Process32FirstW(Microsoft.Win32.SafeHandles.SafeFileHandle snapshot, ref ProcessEntry entry);

    [LibraryImport("kernel32")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool Process32NextW(Microsoft.Win32.SafeHandles.SafeFileHandle snapshot, ref ProcessEntry entry);
}
