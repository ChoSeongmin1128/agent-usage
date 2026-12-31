using Windows.Graphics;
using Windows.Win32;
using Windows.Win32.Foundation;
using Windows.Win32.UI.Shell;
using Windows.Win32.UI.WindowsAndMessaging;

namespace AgentUsage;

/// <summary>알림 영역의 아이콘. 누른 것과 마우스를 올린 것을 알린다.</summary>
internal sealed class TrayIcon : IDisposable
{
    private const uint Message = PInvoke.WM_APP + 1;
    /// <summary>글쇠로 고름(NIN_SELECT | NINF_KEY)</summary>
    private const uint KeySelect = PInvoke.NIN_SELECT | 1;
    /// <summary>
    /// 번호가 없으면 윈도우는 파일의 위치로 아이콘을 구별한다. 스토어는 업데이트마다 설치 폴더를 바꾸므로, 사용자가 작업 표시줄에 꺼내 둔 아이콘이
    /// 다시 숨는다.
    /// </summary>
#if STAGING
    private static readonly Guid Identity = new("686FED21-22B6-43CF-923E-6B213D678A2D");
#else
    private static readonly Guid Identity = new("3F5DDA01-4118-4731-B851-C71A4657B800");
#endif
    private bool hasIdentity = true;
    private readonly HWND window;
    private readonly HICON icon;

    /// <param name="window">아이콘에서 온 메시지를 받을 창</param>
    internal TrayIcon(HWND window)
    {
        this.window = window;
        var size = (int)Math.Round(16 * PInvoke.GetDpiForWindow(window) / 96.0);
        unsafe
        {
            fixed (char* file = Path.Combine(AppContext.BaseDirectory, "Assets", "app.ico"))
                icon = (HICON)PInvoke.LoadImage(HINSTANCE.Null, file, GDI_IMAGE_TYPE.IMAGE_ICON, size, size, IMAGE_FLAGS.LR_LOADFROMFILE).Value;
        }
        Add();
    }

    internal event Action? Clicked;
    internal event Action? MenuRequested;
    internal event Action<bool>? HoverChanged;

    /// <summary>탐색기가 다시 시작하면 아이콘도 다시 넣어야 한다.</summary>
    internal void Add()
    {
#if DEBUG
        if (PanelTimings.IsOffScreen) return;
#endif
        var data = Icon();
        if (!PInvoke.Shell_NotifyIcon(NOTIFY_ICON_MESSAGE.NIM_ADD, data) && hasIdentity)
        {
            // 서명이 없는 파일을 다른 폴더에서 켜면 같은 번호를 받아 주지 않는다.
            hasIdentity = false;
            data = Icon();
            PInvoke.Shell_NotifyIcon(NOTIFY_ICON_MESSAGE.NIM_ADD, data);
        }
        data.Anonymous.uVersion = PInvoke.NOTIFYICON_VERSION_4;
        PInvoke.Shell_NotifyIcon(NOTIFY_ICON_MESSAGE.NIM_SETVERSION, data);
    }

    /// <summary>아이콘에서 온 메시지면 처리하고 참을 돌려준다.</summary>
    internal bool Handle(uint message, LPARAM parameter)
    {
        if (message != Message) return false;
        switch ((uint)parameter.Value & 0xFFFF)
        {
            case PInvoke.NIN_SELECT or KeySelect: Clicked?.Invoke(); break;
            case PInvoke.WM_CONTEXTMENU: MenuRequested?.Invoke(); break;
            case PInvoke.NIN_POPUPOPEN: HoverChanged?.Invoke(true); break;
            case PInvoke.NIN_POPUPCLOSE: HoverChanged?.Invoke(false); break;
        }
        return true;
    }

    internal unsafe RectInt32? Bounds
    {
        get
        {
            var identifier = new NOTIFYICONIDENTIFIER { cbSize = (uint)sizeof(NOTIFYICONIDENTIFIER), hWnd = window, uID = 1, guidItem = hasIdentity ? Identity : default };
            return PInvoke.Shell_NotifyIconGetRect(identifier, out var rect).Succeeded ? new(rect.X, rect.Y, rect.Width, rect.Height) : null;
        }
    }

    private NOTIFYICONDATAW Icon()
    {
        var data = Data(NOTIFY_ICON_DATA_FLAGS.NIF_MESSAGE | NOTIFY_ICON_DATA_FLAGS.NIF_ICON | NOTIFY_ICON_DATA_FLAGS.NIF_TIP);
        data.uCallbackMessage = Message;
        data.hIcon = icon;
        data.szTip = AppPaths.AppName;
        return data;
    }

    private unsafe NOTIFYICONDATAW Data(NOTIFY_ICON_DATA_FLAGS flags) => new()
    {
        cbSize = (uint)sizeof(NOTIFYICONDATAW), hWnd = window, uID = 1, guidItem = hasIdentity ? Identity : default,
        uFlags = flags | (hasIdentity ? NOTIFY_ICON_DATA_FLAGS.NIF_GUID : 0),
    };

    public void Dispose()
    {
        PInvoke.Shell_NotifyIcon(NOTIFY_ICON_MESSAGE.NIM_DELETE, Data(0));
        PInvoke.DestroyIcon(icon);
    }
}
