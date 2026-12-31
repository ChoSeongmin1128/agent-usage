using Microsoft.Win32;
using Windows.ApplicationModel;

namespace AgentUsage;

/// <summary>로그인할 때 저절로 켜는 등록. 이 사용자에게만 적용된다.</summary>
internal static class StartupEntry
{
    private const string Entries = @"Software\Microsoft\Windows\CurrentVersion\Run";
    private const string Approvals = @"Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run";
    /// <summary>Package.xml의 TaskId</summary>
    private const string PackageTask = "AgentUsage";

    internal static bool IsOn
    {
        get
        {
            if (AppPackage.IsPresent) return Task(task => task.State) is StartupTaskState.Enabled or StartupTaskState.EnabledByPolicy;
            using var key = Registry.CurrentUser.OpenSubKey(Entries);
            return key?.GetValue(AppPaths.AppName) is string;
        }
        set
        {
            if (AppPackage.IsPresent)
            {
                Task(task =>
                {
                    if (!value) task.Disable();
                    return value ? task.RequestEnableAsync().AsTask().GetAwaiter().GetResult() : task.State;
                });
                return;
            }
            using var key = Registry.CurrentUser.CreateSubKey(Entries);
            if (value) key.SetValue(AppPaths.AppName, $"\"{Environment.ProcessPath}\""); else key.DeleteValue(AppPaths.AppName, throwOnMissingValue: false);
        }
    }

    /// <summary>작업 관리자에서 껐으면 앱이 되돌릴 수 없어 알리기만 한다.</summary>
    internal static string? Note => IsBlocked ? Say("Windows에서 이 앱의 자동 시작이 꺼져 있습니다.", "Startup for this app is turned off in Windows.") : null;

    private static bool IsBlocked
    {
        get
        {
            if (AppPackage.IsPresent) return Task(task => task.State) == StartupTaskState.DisabledByUser;
            using var key = Registry.CurrentUser.OpenSubKey(Approvals);
            return IsOn && key?.GetValue(AppPaths.AppName) is byte[] { Length: > 0 } state && (state[0] & 1) == 1;
        }
    }

    /// <summary>화면 스레드에서 기다리면 멈출 수 있어 다른 스레드에서 묻는다.</summary>
    private static StartupTaskState Task(Func<StartupTask, StartupTaskState> use) =>
        System.Threading.Tasks.Task.Run(async () => use(await StartupTask.GetAsync(PackageTask))).GetAwaiter().GetResult();
}
