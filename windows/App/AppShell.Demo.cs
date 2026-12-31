#if DEBUG
using Microsoft.UI.Xaml.Controls;
using Windows.Graphics;

namespace AgentUsage;

/// <summary>화면을 그림으로 저장하고 여는 시간을 잴 때만 쓰는 일</summary>
internal sealed partial class AppShell
{
    internal Windows.Win32.Foundation.HWND PopoverWindow => popover.Handle;
    internal Windows.Win32.Foundation.HWND SummaryWindow => summary.Handle;

    /// <summary>입력을 만들지 않고 사용자가 누른 것과 같은 일을 한다.</summary>
    internal void Do(string step)
    {
        switch (step)
        {
            case "summary": OpenSummary(() => bar.Bounds); break;
            case "summary-close": CloseSummary(); break;
            case "popover-close": ClosePopover(); break;
            case "popover": Toggle(() => bar.Bounds); break;
            case "settings": ShowSettings(); break;
            case "detach": OpenPopover(activates: false); Detach(); break;
            case "detached-close": CloseDetached(); break;
            case "clear": MoveOverSettings(); preferences.Change(now => now with { DetachedOpacity = 60 }); break;
            case "opacity" when popover.Content is { } shown && Find(shown, "불투명도") is Button button: button.Flyout.ShowAt(button); break;
            case "less": preferences.Change(now => now with { DetachedOpacity = 35 }); break;
            case "login": accountActions.SignIn(Service.Codex); break;
            case "web": ((IAccountScreen)this).SignInToWeb(null, asksForKey: false); break;
            case "web-close": webLogin?.Close(); break;
            case "flash": settings?.Flash(); break;
            case "close": Toggle(() => bar.Bounds); break;
        }
    }

    private void MoveOverSettings()
    {
        if (settings?.Bounds is { } under) windowState.Change(state => state with { X = under.X + 40, Y = under.Y + 120 });
        popover.Fit();
    }

    /// <summary>화면에 보이는 창의 자리. 작업 표시줄은 표시의 앞뒤를 함께 본다.</summary>
    internal RectInt32? Shown(string step) => step switch
    {
        "tray" => tray.Bounds,
        "taskbar" => taskbar.Bounds,
        "bar" when bar.Bounds is { } place => new(place.X - 60, place.Y - 4, place.Width + 160, place.Height + 4),
        "summary" => summary.IsOpen ? summary.Bounds : null,
        "web" => webLogin?.Bounds,
        "settings" or "login" or "clear" or "opacity" or "less" => settings?.Bounds,
        "popover" => popover.IsOpen ? popover.Bounds : null,
        _ => null,
    };
}
#endif
