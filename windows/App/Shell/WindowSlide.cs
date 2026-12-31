using System.Diagnostics;
using Microsoft.UI.Xaml.Media;
using Windows.Graphics;
using Windows.UI.ViewManagement;
using Windows.Win32.Foundation;

namespace AgentUsage;

/// <param name="Behind">움직이는 동안 이 창의 뒤에 있다. 작업 표시줄을 덮으며 나오지 않게 한다.</param>
internal sealed record SlideStart(ScreenEdge Edge, HWND Behind);

/// <summary>
/// 창이 화면 끝 쪽에서 살짝 움직이며 나오고, 닫으면 그쪽으로 들어간다. 시간과 거리는 같은 일을 하는 EarTrumpet의 것이다.
/// 윈도우의 애니메이션 효과를 껐으면 움직이지 않는다.
/// </summary>
/// <param name="move">자리가 바뀔 때마다 부른다.</param>
internal sealed class WindowSlide(Action move)
{
    private const double Distance = 25;
    private static readonly TimeSpan Length = TimeSpan.FromMilliseconds(130);
    private readonly UISettings settings = new();
    /// <summary>제자리에서 벗어난 만큼. 1이면 <see cref="Distance"/>만큼 떨어져 있다.</summary>
    private double away;
    private bool isLeaving;
    private long startedAt;
    private Action? left;

    internal SlideStart? Start { get; private set; }

    internal bool IsMoving { get; private set; }

    /// <summary>곧 보일 창을 떨어진 자리에 둔다. <paramref name="start"/>가 없으면 제자리에서 나온다.</summary>
    internal void Prepare(SlideStart? start)
    {
        Finish();
        Start = settings.AnimationsEnabled ? start : null;
        away = Start is null ? 0 : 1;
    }

    internal PointInt32 Shift(double scale)
    {
        var far = (int)Math.Round(Distance * scale * away);
        return Start?.Edge switch
        {
            ScreenEdge.Left => new(-far, 0),
            ScreenEdge.Top => new(0, -far),
            ScreenEdge.Right => new(far, 0),
            ScreenEdge.Bottom => new(0, far),
            _ => default,
        };
    }

    internal void Enter()
    {
        if (away > 0) Run(isLeaving: false);
    }

    /// <summary>들어간 뒤 <paramref name="left"/>를 부른다.</summary>
    /// <returns>움직이지 않는 창이면 거짓</returns>
    internal bool Leave(Action left)
    {
        if (Start is null) return false;
        this.left = left;
        Run(isLeaving: true);
        return true;
    }

    /// <summary>하던 움직임을 바로 끝낸다.</summary>
    internal void Finish()
    {
        if (!IsMoving) return;
        CompositionTarget.Rendering -= Draw;
        IsMoving = false;
        away = isLeaving ? 1 : 0;
        move();
        var done = left;
        left = null;
        done?.Invoke();
    }

    private void Run(bool isLeaving)
    {
        (this.isLeaving, startedAt) = (isLeaving, Stopwatch.GetTimestamp());
        if (IsMoving) return;
        IsMoving = true;
        CompositionTarget.Rendering += Draw;
    }

    private void Draw(object? sender, object frame)
    {
        var passed = Stopwatch.GetElapsedTime(startedAt) / Length;
        if (passed >= 1)
        {
            Finish();
            return;
        }
        // 빠르게 시작해 부드럽게 멈춘다.
        var rest = Math.Pow(1 - passed, 5);
        away = isLeaving ? 1 - rest : rest;
        move();
    }
}
