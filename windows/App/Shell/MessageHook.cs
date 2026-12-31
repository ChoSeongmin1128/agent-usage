using Windows.Win32;
using Windows.Win32.Foundation;
using Windows.Win32.UI.Shell;

namespace AgentUsage;

/// <summary>창에 온 메시지를 먼저 본다. 값을 돌려주면 그 값으로 답하고 null이면 원래대로 처리한다.</summary>
internal sealed class MessageHook : IDisposable
{
    private readonly HWND window;
    // 창이 부르는 동안 사라지지 않게 붙들어 둔다.
    private readonly SUBCLASSPROC callback;

    internal MessageHook(HWND window, Func<uint, WPARAM, LPARAM, LRESULT?> handle)
    {
        this.window = window;
        callback = (target, message, first, second, _, _) =>
            handle(message, first, second) ?? PInvoke.DefSubclassProc(target, message, first, second);
        PInvoke.SetWindowSubclass(window, callback, (nuint)GetHashCode(), 0);
    }

    public void Dispose() => PInvoke.RemoveWindowSubclass(window, callback, (nuint)GetHashCode());
}
