using Microsoft.UI.Dispatching;
using Microsoft.Windows.AppNotifications;
using Microsoft.Windows.AppNotifications.Builder;

namespace AgentUsage;

/// <summary>윈도우 알림. 누르면 팝오버를 연다.</summary>
internal sealed class Notifications : IDisposable
{
    private readonly DispatcherQueue queue = DispatcherQueue.GetForCurrentThread();
    private readonly bool isAvailable = AppNotificationManager.IsSupported();

    internal Notifications()
    {
        if (!isAvailable) return;
        AppNotificationManager.Default.NotificationInvoked += (_, _) => queue.TryEnqueue(() => Clicked?.Invoke());
        // 패키지로 설치한 앱의 이름과 아이콘은 Package.xml에 있다.
        if (AppPackage.IsPresent) AppNotificationManager.Default.Register();
        else AppNotificationManager.Default.Register(AppPaths.AppName, new Uri(Path.Combine(AppContext.BaseDirectory, "Assets", "app.ico")));
    }

    internal event Action? Clicked;

    /// <summary>사용자가 윈도우 설정에서 이 앱의 알림을 껐는지</summary>
    internal bool IsDenied => isAvailable && AppNotificationManager.Default.Setting != AppNotificationSetting.Enabled;

    internal void Show(string title, string body)
    {
        if (isAvailable) AppNotificationManager.Default.Show(new AppNotificationBuilder().AddText(title).AddText(body).BuildNotification());
    }

    public void Dispose()
    {
        if (isAvailable) AppNotificationManager.Default.Unregister();
    }
}
