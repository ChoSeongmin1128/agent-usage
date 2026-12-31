using Microsoft.UI.Dispatching;
using Microsoft.UI.Windowing;
using Microsoft.Win32;
using Windows.Graphics;
using Windows.Win32;
using Windows.Win32.Foundation;
using Windows.Win32.UI.Accessibility;
using Windows.Win32.UI.WindowsAndMessaging;

namespace AgentUsage;

/// <summary>주 화면의 작업 표시줄. 자리나 빈칸이 바뀌거나 가려지면 알린다.</summary>
internal sealed class Taskbar : IDisposable
{
    private readonly WINEVENTPROC onEvent;
    private readonly DispatcherQueueTimer settling;
    private readonly DispatcherQueueTimer checking;
    private readonly TaskbarButtons buttons;
    private readonly List<HWINEVENTHOOK> hooks = [];
    private readonly uint windowChanged = PInvoke.RegisterWindowMessage("SHELLHOOK");
    private HWND window;

    internal Taskbar()
    {
        buttons = new(() => IsOut, () => Changed?.Invoke());
        var queue = DispatcherQueue.GetForCurrentThread();
        // 전체 화면이 되거나 작업 표시줄이 숨는 것, 단추가 늘고 주는 것은 알림보다 조금 늦게 끝난다.
        settling = queue.CreateTimer();
        (settling.Interval, settling.IsRepeating) = (TimeSpan.FromMilliseconds(400), false);
        settling.Tick += (_, _) => Check();
        checking = queue.CreateTimer();
        checking.Interval = TimeSpan.FromSeconds(5);
        checking.Tick += (_, _) => Check();
        onEvent = (_, _, _, _, _, _, _) => CheckTwice();
        Watch();
        checking.Start();
    }

    internal event Action? Changed;

    internal static bool IsDark => !IsLight("SystemUsesLightTheme");
    /// <summary>앱 창의 밝기. 작업 표시줄과 따로 고를 수 있다.</summary>
    internal static bool AreAppsDark => !IsLight("AppsUseLightTheme");

    private static bool IsLight(string name) =>
        Registry.GetValue(@"HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize", name, 1) is not 0;

    /// <summary>탐색기가 다시 시작하면 창이 새로 생긴다.</summary>
    internal unsafe void Watch()
    {
        Unhook();
        window = PInvoke.FindWindow("Shell_TrayWnd", null);
        Check();
        const uint flags = PInvoke.WINEVENT_OUTOFCONTEXT | PInvoke.WINEVENT_SKIPOWNPROCESS;
        hooks.Add(PInvoke.SetWinEventHook(PInvoke.EVENT_SYSTEM_FOREGROUND, PInvoke.EVENT_SYSTEM_FOREGROUND, HMODULE.Null, onEvent, 0, 0, flags));
        if (window.IsNull) return;
        uint process;
        var thread = PInvoke.GetWindowThreadProcessId(window, &process);
        hooks.Add(PInvoke.SetWinEventHook(PInvoke.EVENT_OBJECT_LOCATIONCHANGE, PInvoke.EVENT_OBJECT_LOCATIONCHANGE, HMODULE.Null, onEvent, process, thread, flags));
    }

    internal double Scale => window.IsNull ? 1 : PInvoke.GetDpiForWindow(window) / 96.0;

    internal RectInt32? Bounds => Rect(window) is { } bar ? WindowPlace.Seen(bar, Rect(PInvoke.FindWindowEx(window, HWND.Null, "Start", null))) : null;

    /// <summary>작업 표시줄이 숨어 있어도 다 나왔을 때 가리지 않는 영역</summary>
    internal RectInt32 FreeArea => Bounds is { } bar ? WindowPlace.Free(DisplayArea.Primary.WorkArea, DisplayArea.Primary.OuterBounds, bar) : DisplayArea.Primary.WorkArea;

    /// <summary>여기서 여는 창이 나오는 쪽</summary>
    internal SlideStart? SlideStart => Bounds is { } bar ? new(WindowPlace.EdgeOf(bar, DisplayArea.Primary.OuterBounds), window) : null;

    /// <summary>앱 단추와 트레이 사이의 빈칸. 올라오거나 내려가는 동안에는 함께 움직인다. 작업 표시줄이 보이지 않거나 단추를 아직 읽지 못했으면 null이다.</summary>
    internal RectInt32? Gap => VisibleBounds is { } bar && Rect(PInvoke.FindWindowEx(window, HWND.Null, "TrayNotifyWnd", null)) is { } tray
        && TaskbarGap.Between(buttons.Current, tray.X) is { } gap ? new(gap.Left, bar.Y, gap.Width, bar.Height) : null;

    /// <summary>작업 표시줄이 숨었거나 전체 화면 앱에 가려지면 null이다.</summary>
    private RectInt32? VisibleBounds
    {
        get
        {
            if (window.IsNull || !PInvoke.IsWindowVisible(window) || Bounds is not { } bar) return null;
            // 전체 화면 앱이 앞에 오면 탐색기가 작업 표시줄을 맨 위에서 내린다.
            var style = (WINDOW_EX_STYLE)PInvoke.GetWindowLong(window, WINDOW_LONG_PTR_INDEX.GWL_EXSTYLE);
            if (!style.HasFlag(WINDOW_EX_STYLE.WS_EX_TOPMOST)) return null;
            // 숨은 작업 표시줄은 다시 부를 수 있게 화면 끝에 2픽셀쯤 남는다.
            return Shown(bar) <= bar.Height / 8 ? null : bar;
        }
    }

    /// <summary>다 나와서 멈췄는지</summary>
    private bool IsOut => VisibleBounds is { } bar && Shown(bar) == bar.Height;

    /// <summary>화면에 나온 높이</summary>
    private static int Shown(RectInt32 bar)
    {
        var screen = DisplayArea.Primary.OuterBounds;
        return Math.Min(bar.Y + bar.Height, screen.Y + screen.Height) - Math.Max(bar.Y, screen.Y);
    }

    /// <summary>뒤에서 창이 생기거나 사라지면 앞에 있는 창은 그대로여도 단추가 바뀐다. 그 소식을 이 창으로 받는다.</summary>
    internal void Listen(HWND listener) => PInvoke.RegisterShellHookWindow(listener);

    /// <summary>이 창에 온 메시지를 본다. 단추가 바뀔 만한 일이면 다시 읽는다.</summary>
    internal void Handle(uint message, WPARAM change)
    {
        var isWindow = message == windowChanged && change.Value is PInvoke.HSHELL_WINDOWCREATED or PInvoke.HSHELL_WINDOWDESTROYED;
        if (!isWindow && message is not (PInvoke.WM_SETTINGCHANGE or PInvoke.WM_DISPLAYCHANGE)) return;
        // 숨었거나 움직이는 동안에는 탐색기가 답하지 않는다. 다 나온 뒤에 새로 읽을 때까지 보이지 않는다.
        if (!IsOut) buttons.Forget();
        CheckTwice();
    }

    private void CheckTwice()
    {
        Check();
        settling.Start();
    }

    private void Check()
    {
        if (IsOut) buttons.Read(window);
        Changed?.Invoke();
    }

    private static RectInt32? Rect(HWND window) =>
        !window.IsNull && PInvoke.GetWindowRect(window, out var rect) ? new(rect.X, rect.Y, rect.Width, rect.Height) : null;

    private void Unhook()
    {
        foreach (var hook in hooks) PInvoke.UnhookWinEvent(hook);
        hooks.Clear();
    }

    public void Dispose()
    {
        settling.Stop();
        checking.Stop();
        Unhook();
    }
}
