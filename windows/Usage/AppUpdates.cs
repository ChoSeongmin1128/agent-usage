namespace AgentUsage;

/// <summary>새 버전이 나오는 곳. 앱에서는 Microsoft Store다.</summary>
public interface IUpdateSource
{
    Task<bool> HasUpdate();

    /// <summary>윈도우가 묻지 않고 설치할 수 있는지. 스토어의 자동 업데이트를 껐거나 데이터 요금제 연결이면 묻는다.</summary>
    bool InstallsSilently { get; }

    /// <summary>설치가 되면 앱이 끝나고 새 버전으로 다시 켜진다.</summary>
    /// <returns>하지 못했으면 거짓. 사용자가 그만두었으면 참이다.</returns>
    Task<bool> Install(bool silently);
}

/// <summary>
/// 하루에 한 번 새 버전을 확인하고, 화면이 닫혀 있을 때 설치한다. 트레이에 늘 켜져 있는 앱은 스토어가 혼자서 바꾸지 못한다.
/// 만든 스레드에서만 부른다.
/// </summary>
/// <param name="comesBack">설치하느라 끝난 앱을 윈도우가 다시 켜 줄 때가 되면 끝난다. 그 전에는 설치하지 않는다.</param>
public sealed class AppUpdates(IUpdateSource source, Func<bool> mayRestart, Task comesBack) : IDisposable
{
    /// <summary>윈도우는 켜진 지 60초가 안 된 앱을 다시 켜지 않는다.</summary>
    public static readonly TimeSpan ComesBackAfter = TimeSpan.FromSeconds(65);

    private readonly CancellationTokenSource stopping = new();
    private bool isInstalling;

    /// <summary>설치할 새 버전이 있는지</summary>
    public bool IsReady { get; private set; }

    public async void Start()
    {
        using var clock = new PeriodicTimer(TimeSpan.FromDays(1));
        try
        {
            do
            {
                if (await Check() is true) await InstallIfIdle();
            }
            while (await clock.WaitForNextTickAsync(stopping.Token));
        }
        catch (OperationCanceledException)
        {
        }
    }

    /// <returns>확인하지 못했으면 null</returns>
    public async Task<bool?> Check()
    {
        bool isReady;
        try
        {
            isReady = await source.HasUpdate();
        }
        catch (Exception)
        {
            // 인터넷이 끊겼거나 스토어를 쓸 수 없다. 다음에 다시 확인한다.
            return null;
        }
        IsReady = isReady;
        return isReady;
    }

    /// <summary>창을 닫을 때처럼 앱을 다시 켜도 되는 때에 부른다. 윈도우가 물어야 하면 사용자가 누를 때까지 기다린다.</summary>
    public async Task InstallIfIdle()
    {
        if (!IsReady) return;
        await comesBack;
        if (IsReady && mayRestart() && source.InstallsSilently) await Install(silently: true);
    }

    /// <summary>윈도우가 묻지 않고 설치할 수 있는지</summary>
    public bool InstallsItself => source.InstallsSilently;

    /// <returns>하지 못했으면 거짓</returns>
    public Task<bool> Install() => Install(source.InstallsSilently);

    private async Task<bool> Install(bool silently)
    {
        if (isInstalling) return true;
        isInstalling = true;
        try
        {
            await comesBack;
            return await source.Install(silently);
        }
        catch (Exception)
        {
            // 받다가 끊겼다. 메뉴에 남아 있어 다시 할 수 있다.
            return false;
        }
        finally
        {
            isInstalling = false;
        }
    }

    public void Dispose() => stopping.Cancel();
}
