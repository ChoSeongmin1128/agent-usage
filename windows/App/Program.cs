using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Microsoft.Windows.AppLifecycle;

namespace AgentUsage;

public static class Program
{
    [STAThread]
    public static void Main()
    {
        WinRT.ComWrappersSupport.InitializeComWrappers();
        var first = AppInstance.FindOrRegisterForKey(AppPaths.AppName);
        if (!first.IsCurrent && !IsCapturing)
        {
            // 화면 스레드에서 기다리면 넘기기가 끝나지 않는다.
            Task.Run(async () => await first.RedirectActivationToAsync(AppInstance.GetCurrent().GetActivatedEventArgs())).Wait();
            return;
        }
        Application.Start(parameters =>
        {
            var queue = DispatcherQueue.GetForCurrentThread();
            SynchronizationContext.SetSynchronizationContext(new DispatcherQueueSynchronizationContext(queue));
            var app = new App();
            first.Activated += (_, _) => queue.TryEnqueue(app.Reopen);
        });
    }

#if DEBUG
    private static bool IsCapturing => Captures.Folder is not null || PanelTimings.Folder is not null;
#else
    private const bool IsCapturing = false;
#endif
}
