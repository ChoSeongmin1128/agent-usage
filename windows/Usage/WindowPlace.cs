using Windows.Graphics;

namespace AgentUsage;

public enum ScreenEdge { Left, Top, Right, Bottom }

/// <summary>작업 표시줄이나 트레이에서 여는 창의 자리. 모두 화면의 픽셀이다.</summary>
public static class WindowPlace
{
    /// <summary>눈에 보이는 작업 표시줄. 터치되는 기기에서는 작업 표시줄 창이 위로 더 커서 시작 단추의 높이로 안다.</summary>
    public static RectInt32 Seen(RectInt32 taskbar, RectInt32? start) => start is { Height: > 0 and var height } && height < taskbar.Height && taskbar.Width > taskbar.Height
        ? taskbar with { Y = taskbar.Y + taskbar.Height - height, Height = height } : taskbar;

    /// <summary>작업 표시줄이 붙어 있는 쪽. 위나 아래에 있으면 가로로, 옆에 있으면 세로로 길다.</summary>
    public static ScreenEdge EdgeOf(RectInt32 taskbar, RectInt32 screen) => taskbar.Width >= taskbar.Height
        ? taskbar.Y + taskbar.Height / 2 < screen.Y + screen.Height / 2 ? ScreenEdge.Top : ScreenEdge.Bottom
        : taskbar.X + taskbar.Width / 2 < screen.X + screen.Width / 2 ? ScreenEdge.Left : ScreenEdge.Right;

    /// <summary>
    /// 작업 표시줄이 다 나와도 가리지 않는 영역. 작업 표시줄을 자동으로 숨기면 시스템은 화면 끝까지 쓸 수 있다고 알리므로
    /// 숨어 있을 때도 그 두께만큼 비운다.
    /// </summary>
    /// <param name="work">시스템이 알리는 작업 영역</param>
    /// <param name="taskbar">작업 표시줄의 지금 자리. 숨으면 두께는 그대로이고 화면 밖으로 밀려나 있다.</param>
    public static RectInt32 Free(RectInt32 work, RectInt32 screen, RectInt32 taskbar)
    {
        var (left, top, right, bottom) = (work.X, work.Y, work.X + work.Width, work.Y + work.Height);
        switch (EdgeOf(taskbar, screen))
        {
            case ScreenEdge.Left: left = Math.Max(left, screen.X + taskbar.Width); break;
            case ScreenEdge.Top: top = Math.Max(top, screen.Y + taskbar.Height); break;
            case ScreenEdge.Right: right = Math.Min(right, screen.X + screen.Width - taskbar.Width); break;
            case ScreenEdge.Bottom: bottom = Math.Min(bottom, screen.Y + screen.Height - taskbar.Height); break;
        }
        return new(left, top, right - left, bottom - top);
    }

    /// <summary>누른 자리의 바로 위 가운데. 위에 자리가 없으면 영역 안으로 들어오고, 누른 자리를 모르면 오른쪽 아래다.</summary>
    /// <param name="gap">누른 자리나 화면 끝과 띄울 거리</param>
    public static PointInt32 Above(RectInt32? pressed, SizeInt32 size, RectInt32 free, int gap)
    {
        var center = pressed is { } place ? place.X + place.Width / 2 : free.X + free.Width;
        // 숨겨진 아이콘 창에 있는 아이콘을 눌렀으면 그 위에 띄운다.
        var bottom = Math.Min(pressed?.Y ?? int.MaxValue, free.Y + free.Height) - gap;
        return Inside(new(center - size.Width / 2, bottom - size.Height), size, new(free.X + gap, free.Y + gap, free.Width - 2 * gap, free.Height - 2 * gap));
    }

    /// <summary>영역 밖으로 나가지 않게 옮긴 자리. 영역보다 크면 왼쪽 위를 맞춘다.</summary>
    public static PointInt32 Inside(PointInt32 point, SizeInt32 size, RectInt32 area) => new(
        Math.Max(area.X, Math.Min(point.X, area.X + area.Width - size.Width)),
        Math.Max(area.Y, Math.Min(point.Y, area.Y + area.Height - size.Height)));
}
