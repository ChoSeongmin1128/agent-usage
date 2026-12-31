namespace AgentUsage;

/// <summary>세션 폴더의 변경 알림으로 "지금 쓰는 중"인지 판단한다. 파일 내용은 읽지 않는다.</summary>
public sealed class ActivityMonitor(AppPaths paths) : IDisposable
{
    private readonly Dictionary<Service, FileSystemWatcher> watchers = [];
    private readonly Dictionary<Service, DateTimeOffset> activeAt = [];
    private readonly Lock gate = new();
    private readonly IReadOnlyDictionary<Service, string> folders = new Dictionary<Service, string>
    {
        [Service.Claude] = Path.Combine(paths.Home, ".claude", "projects"),
        [Service.Codex] = Path.Combine(paths.Home, ".codex", "sessions"),
    };

    /// <summary>쓰기 시작했을 때. 이어서 쓰는 동안에는 다시 부르지 않는다. 다른 스레드에서 온다.</summary>
    public event Action? Started;

    public IReadOnlyDictionary<string, DateTimeOffset> ActiveAt
    {
        get
        {
            lock (gate) return activeAt.ToDictionary(item => item.Key.Key(), item => item.Value);
        }
    }

    /// <summary>앱을 켠 뒤 처음 생긴 세션 폴더도 감시를 시작한다.</summary>
    public void WatchNewFolders()
    {
        foreach (var (service, folder) in folders)
        {
            if (watchers.ContainsKey(service) || !Directory.Exists(folder)) continue;
            var watcher = new FileSystemWatcher(folder)
            {
                IncludeSubdirectories = true, NotifyFilter = NotifyFilters.LastWrite | NotifyFilters.FileName,
            };
            watcher.Changed += (_, _) => Record(service);
            watcher.Created += (_, _) => Record(service);
            // 한꺼번에 너무 많이 바뀌어 알림을 놓친 것도 쓰는 중이다.
            watcher.Error += (_, _) => Record(service);
            watcher.EnableRaisingEvents = true;
            watchers[service] = watcher;
        }
    }

    private void Record(Service service)
    {
        bool isNew;
        lock (gate)
        {
            var now = DateTimeOffset.UtcNow;
            isNew = !activeAt.TryGetValue(service, out var previous) || now - previous > TimeSpan.FromMinutes(1);
            activeAt[service] = now;
        }
        if (isNew) Started?.Invoke();
    }

    public void Dispose()
    {
        foreach (var watcher in watchers.Values) watcher.Dispose();
    }
}
