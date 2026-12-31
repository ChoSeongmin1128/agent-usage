using Windows.Services.Store;
using Windows.Win32;
using Windows.Win32.Foundation;
using Windows.Win32.System.Recovery;

namespace AgentUsage;

/// <summary>Microsoft Store에 올라온 새 버전. 스토어 앱을 열지 않고 받는다.</summary>
internal sealed class StoreUpdates : IUpdateSource
{
    private readonly StoreContext store = StoreContext.GetDefault();
    private IReadOnlyList<StorePackageUpdate> updates = [];

    /// <param name="owner">윈도우가 설치할지 물을 때 주인이 될 창</param>
    internal StoreUpdates(HWND owner) => WinRT.Interop.InitializeWithWindow.Initialize(store, owner);

    public bool InstallsSilently => store.CanSilentlyDownloadStorePackageUpdates;

    public async Task<bool> HasUpdate() => (updates = await store.GetAppAndOptionalStorePackageUpdatesAsync()).Count > 0;

    public async Task<bool> Install(bool silently)
    {
        // 설치하면서 끝낸 앱만 윈도우가 다시 켠다.
        PInvoke.RegisterApplicationRestart("", REGISTER_APPLICATION_RESTART_FLAGS.RESTART_NO_CRASH | REGISTER_APPLICATION_RESTART_FLAGS.RESTART_NO_HANG | REGISTER_APPLICATION_RESTART_FLAGS.RESTART_NO_REBOOT);
        var result = silently ? await store.TrySilentDownloadAndInstallStorePackageUpdatesAsync(updates)
            : await store.RequestDownloadAndInstallStorePackageUpdatesAsync(updates);
        return result.OverallState is StorePackageUpdateState.Completed or StorePackageUpdateState.Canceled;
    }
}
