namespace AgentUsage;

/// <summary>서비스 장애를 5분마다 확인한다. 만든 스레드에서만 부른다.</summary>
public sealed class ServiceStatusMonitor(UsageCore core) : IDisposable
{
    private readonly CancellationTokenSource stopping = new();

    public IReadOnlyDictionary<Service, ServiceIssue> Issues { get; private set; } = new Dictionary<Service, ServiceIssue>();

    public event Action? Changed;

    public async void Start()
    {
        using var clock = new PeriodicTimer(TimeSpan.FromMinutes(5));
        try
        {
            do await Check(); while (await clock.WaitForNextTickAsync(stopping.Token));
        }
        catch (OperationCanceledException)
        {
        }
    }

    /// <summary>확인하지 못한 서비스는 마지막으로 확인한 것이 남는다.</summary>
    private async Task Check()
    {
        var answers = await core.ServiceIssues();
        if (stopping.IsCancellationRequested) return;
        var issues = new Dictionary<Service, ServiceIssue>(Issues);
        foreach (var service in Services.All)
        {
            if (!answers.TryGetValue(service.Key(), out var issue)) continue;
            if (issue is null) issues.Remove(service); else issues[service] = issue;
        }
        var isChanged = issues.Count != Issues.Count || issues.Any(item => Issues.GetValueOrDefault(item.Key) != item.Value);
        Issues = issues;
        if (isChanged) Changed?.Invoke();
    }

    public void Dispose() => stopping.Cancel();
}
