using Windows.Win32;
using Windows.Win32.Foundation;
using Windows.Win32.UI.WindowsAndMessaging;

namespace AgentUsage;

/// <summary>앱의 창이 모두 닫힌 뒤에도 띄울 수 있는 윈도우 기본 안내</summary>
internal static class NativeAlert
{
    internal static void Show(string title, string text) => PInvoke.MessageBox(HWND.Null, text, title, MESSAGEBOX_STYLE.MB_OK | MESSAGEBOX_STYLE.MB_ICONWARNING | MESSAGEBOX_STYLE.MB_SETFOREGROUND);
}
