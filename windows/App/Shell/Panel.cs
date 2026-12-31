using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text.Json;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.Graphics;
using Windows.System;
using Windows.Win32;
using Windows.Win32.Foundation;
using Windows.Win32.Graphics.Dwm;
using Windows.Win32.UI.WindowsAndMessaging;

namespace AgentUsage;

/// <summary>
/// 늘 위에 있고 제목 줄이 없는 작은 창. 내용의 크기를 따르고 작업 전환 목록에 나오지 않는다.
/// 배경이 비어 있어 내용이 칠한 만큼만 보인다.
/// 닫혀 있을 때도 가린 채로 띄워 두어, 열면 내용이 바로 나온다.
/// </summary>
internal sealed class Panel
{
    /// <summary>창 크기에 눌리지 않고 내용이 제 크기를 갖게 한다.</summary>
    private readonly Canvas canvas = new() { Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent) };
    private readonly Window window;
    private readonly bool takesFocus;
    private readonly MessageHook frame;
    private Func<SizeInt32, PointInt32?> place = _ => null;
    private readonly WindowDrag? drag;
    private readonly WindowCloak cloak;
    private readonly WindowSlide slide;
    private PointInt32 point;
    private bool isPlaced;
    private bool activatesWhenRevealed;
    private long openedAt;
    private string? drawn;

    /// <param name="isMovable">끌어서 옮길 수 있는지</param>
    internal Panel(bool takesFocus, bool isRounded, bool isMovable = false)
    {
        this.takesFocus = takesFocus;
        window = new Window { Content = canvas, SystemBackdrop = new ClearBackdrop() };
        Handle = (HWND)WinRT.Interop.WindowNative.GetWindowHandle(window);
        var presenter = OverlappedPresenter.Create();
        presenter.SetBorderAndTitleBar(false, false);
        (presenter.IsResizable, presenter.IsMaximizable, presenter.IsMinimizable, presenter.IsAlwaysOnTop) = (false, false, false, true);
        window.AppWindow.SetPresenter(presenter);
        window.AppWindow.IsShownInSwitchers = false;
        // 테두리를 꺼도 시스템이 그리는 틀이 한 줄 남는다. 창 전체를 내용이 쓰게 한다.
        frame = new MessageHook(Handle, (message, _, _) => message == PInvoke.WM_NCCALCSIZE ? new LRESULT(0) : null);
        PInvoke.SetWindowPos(Handle, HWND.Null, 0, 0, 0, 0, SET_WINDOW_POS_FLAGS.SWP_FRAMECHANGED | SET_WINDOW_POS_FLAGS.SWP_NOMOVE | SET_WINDOW_POS_FLAGS.SWP_NOSIZE | SET_WINDOW_POS_FLAGS.SWP_NOZORDER | SET_WINDOW_POS_FLAGS.SWP_NOACTIVATE);
        // 도구 창이 아니면 여닫을 때마다 탐색기가 앱 창이 생기고 사라진 것으로 알린다.
        var style = WINDOW_EX_STYLE.WS_EX_TOOLWINDOW | (takesFocus ? 0 : WINDOW_EX_STYLE.WS_EX_NOACTIVATE);
        _ = PInvoke.SetWindowLong(Handle, WINDOW_LONG_PTR_INDEX.GWL_EXSTYLE, PInvoke.GetWindowLong(Handle, WINDOW_LONG_PTR_INDEX.GWL_EXSTYLE) | (int)style);
        SetAttribute(DWMWINDOWATTRIBUTE.DWMWA_WINDOW_CORNER_PREFERENCE, isRounded ? (int)DWM_WINDOW_CORNER_PREFERENCE.DWMWCP_ROUND : (int)DWM_WINDOW_CORNER_PREFERENCE.DWMWCP_DONOTROUND);
        if (!isRounded) SetAttribute(DWMWINDOWATTRIBUTE.DWMWA_BORDER_COLOR, unchecked((int)PInvoke.DWMWA_COLOR_NONE));
        if (isMovable)
        {
            drag = new WindowDrag(window.AppWindow);
            drag.Finished += () =>
            {
                if (IsOpen) Moved?.Invoke();
            };
        }
        slide = new WindowSlide(Slide);
        cloak = new WindowCloak(Handle);
        cloak.Revealed += () =>
        {
            slide.Enter();
            Shown?.Invoke(Stopwatch.GetElapsedTime(openedAt));
            if (!activatesWhenRevealed) return;
            activatesWhenRevealed = false;
#if DEBUG
            if (PanelTimings.IsOffScreen) return;
#endif
            window.Activate();
            PInvoke.SetForegroundWindow(Handle);
        };
        window.AppWindow.Resize(new(1, 1));
        window.AppWindow.Show(false);
        window.Activated += (_, change) =>
        {
            if (change.WindowActivationState == WindowActivationState.Deactivated && IsOpen) Deactivated?.Invoke();
        };
        // 내용을 바꿔도 마우스가 그대로 있는 줄 알도록 내용이 아니라 창에서 듣는다.
        canvas.PointerEntered += (_, _) => Hover(true);
        canvas.PointerExited += (_, _) => Hover(false);
        canvas.KeyDown += (_, key) =>
        {
            if (key.Key != VirtualKey.Escape) return;
            key.Handled = true;
            Escaped?.Invoke();
        };
    }

    internal HWND Handle { get; }
    internal bool IsOpen { get; private set; }
    /// <summary>사용자가 끌어 옮기는 중인지. 그동안 내용을 바꾸면 끌던 것이 끊긴다.</summary>
    internal bool IsMoving => drag is { IsMoving: true };

    internal bool IsPointerOver { get; private set; }
    internal event Action? PointerOverChanged;

    /// <summary>보인 때. 연 뒤로 걸린 시간을 넘긴다.</summary>
    internal event Action<TimeSpan>? Shown;
    internal event Action? Deactivated;
    internal event Action? Escaped;
    /// <summary>사용자가 끌어 옮긴 뒤</summary>
    internal event Action? Moved;

    internal double Scale => PInvoke.GetDpiForWindow(Handle) / 96.0;
    internal PointInt32 Position => window.AppWindow.Position;
    /// <summary>창이 있는 자리. 크기를 재거나 작업 표시줄이 나오기를 기다리느라 아직 놓은 적이 없으면 null이다.</summary>
    internal RectInt32? Bounds => isPlaced && PInvoke.GetWindowRect(Handle, out var rect) ? new(rect.X, rect.Y, rect.Width, rect.Height) : null;
    internal FrameworkElement? Content => canvas.Children.FirstOrDefault() as FrameworkElement;

    /// <summary>시스템이 그리는 테두리를 배경과 가까운 색으로 맞춘다.</summary>
    internal void UseBorder(Look look) => SetAttribute(DWMWINDOWATTRIBUTE.DWMWA_BORDER_COLOR, look.IsDark ? 0x484848 : 0xC8C8C8);

    /// <summary>지금 그려진 것과 다른 내용인지. 다르면 이 내용을 그린 것으로 적어 둔다.</summary>
    internal bool IsNew(params object[] content)
    {
        var text = JsonSerializer.Serialize(content);
        if (drawn == text) return false;
        drawn = text;
        return true;
    }

    /// <summary>같은 내용이어도 다시 그리게 한다.</summary>
    internal void Forget() => drawn = null;

    /// <summary>내용을 바꾼다. 크기가 달라지면 창도 따라간다.</summary>
    internal void Fill(FrameworkElement content)
    {
        content.SizeChanged += (_, _) =>
        {
            if (Content != content) return;
            cloak.ContentChanged();
            if (IsOpen) FitContent();
        };
        drag?.Follow(content);
        canvas.Children.Clear();
        canvas.Children.Add(content);
        cloak.ContentChanged();
    }

    /// <param name="place">창 크기를 받아 놓을 자리를 정한다. 놓을 곳이 없으면 null이다.</param>
    /// <param name="from">창이 움직이며 나오는 쪽. 없으면 제자리에서 나온다.</param>
    /// <returns>놓을 곳이 없어 숨었으면 거짓. 자리가 나면 보인다.</returns>
    internal bool Open(Func<SizeInt32, PointInt32?> place, bool activates, SlideStart? from = null)
    {
        slide.Prepare(from);
        (this.place, IsOpen, activatesWhenRevealed, openedAt) = (place, true, activates && takesFocus, Stopwatch.GetTimestamp());
        return Fit();
    }

    internal void Close()
    {
        if (!IsOpen) return;
        IsOpen = false;
        drag?.Forget();
        // 숨은 창에는 마우스가 나갔다는 알림이 오지 않는다.
        Hover(false);
        if (cloak.IsCloaked || !slide.Leave(Disappear)) Disappear();
    }

    private void Disappear()
    {
        cloak.Hide();
        if (!takesFocus) return;
        // 숨겨야 쓰던 창으로 초점이 돌아간다. 다시 띄우면 내용도 다시 그린다.
        window.AppWindow.Hide();
        window.AppWindow.Show(false);
        cloak.ContentChanged();
    }

    private void Hover(bool isOver)
    {
        if (IsPointerOver == isOver) return;
        IsPointerOver = isOver;
        PointerOverChanged?.Invoke();
    }

    /// <summary>크기와 자리를 다시 정한다. 다른 창이 위로 올라왔으면 다시 맨 위로 온다.</summary>
    /// <returns>놓을 곳이 없어 숨었으면 거짓</returns>
    internal bool Fit()
    {
        canvas.UpdateLayout();
        return FitContent();
    }

    private bool FitContent()
    {
        // 크기가 정해지면 다시 온다.
        if (Content is not { ActualWidth: > 0 } content) return true;
        var size = new SizeInt32((int)Math.Ceiling(content.ActualWidth * Scale), (int)Math.Ceiling(content.ActualHeight * Scale));
        if (place(size) is not { } point)
        {
            cloak.Hide();
            return false;
        }
        Place(point, size);
        isPlaced = true;
        cloak.Reveal();
        return true;
    }

    private void Place(PointInt32 point, SizeInt32 size)
    {
#if DEBUG
        if (PanelTimings.IsOffScreen) point.X -= 20_000;
#endif
        // 앱이 처음 만든 창은 앱이 한 번도 앞에 나온 적이 없으면 맨 위로 올려도 그대로여서 작업 표시줄에 가려진다. 한 번 내렸다가 올리면 올라간다.
        var style = (WINDOW_EX_STYLE)PInvoke.GetWindowLong(Handle, WINDOW_LONG_PTR_INDEX.GWL_EXSTYLE);
        if (!style.HasFlag(WINDOW_EX_STYLE.WS_EX_TOPMOST))
            PInvoke.SetWindowPos(Handle, HWND.HWND_NOTOPMOST, 0, 0, 0, 0, SET_WINDOW_POS_FLAGS.SWP_NOMOVE | SET_WINDOW_POS_FLAGS.SWP_NOSIZE | SET_WINDOW_POS_FLAGS.SWP_NOACTIVATE);
        this.point = point;
        var shift = slide.Shift(Scale);
        PInvoke.SetWindowPos(Handle, HWND.HWND_TOPMOST, point.X + shift.X, point.Y + shift.Y, size.Width, size.Height, SET_WINDOW_POS_FLAGS.SWP_NOACTIVATE);
    }

    private void Slide()
    {
        // 그사이 끌기 시작했으면 끄는 대로 둔다.
        if (IsMoving) return;
        var shift = slide.Shift(Scale);
        var above = slide is { IsMoving: true, Start: { } start } ? start.Behind : HWND.HWND_TOPMOST;
        PInvoke.SetWindowPos(Handle, above, point.X + shift.X, point.Y + shift.Y, 0, 0, SET_WINDOW_POS_FLAGS.SWP_NOSIZE | SET_WINDOW_POS_FLAGS.SWP_NOACTIVATE);
    }

    private void SetAttribute(DWMWINDOWATTRIBUTE name, int value)
    {
        unsafe
        {
            PInvoke.DwmSetWindowAttribute(Handle, name, &value, sizeof(int));
        }
    }
}

/// <summary>뒤가 그대로 비치는 창 배경</summary>
internal sealed partial class ClearBackdrop : SystemBackdrop
{
    private static readonly WindowsQueue Queue = new();
    private MessageHook? hook;

    protected override void OnTargetConnected(Microsoft.UI.Composition.ICompositionSupportsSystemBackdrop target, XamlRoot root)
    {
        base.OnTargetConnected(target, root);
        Queue.Ensure();
        var window = (HWND)Microsoft.UI.Win32Interop.GetWindowFromWindowId(root.ContentIslandEnvironment.AppWindowId);
        Clear(window);
        // 시스템이 배경을 검게 칠하기 전에 먼저 비운다.
        hook = new MessageHook(window, (message, first, _) =>
        {
            if (message != PInvoke.WM_ERASEBKGND) return null;
            PInvoke.GetClientRect(window, out var area);
            using var brush = PInvoke.CreateSolidBrush_SafeHandle(new COLORREF(0));
            PInvoke.FillRect(new Windows.Win32.Graphics.Gdi.HDC((nint)first.Value), area, brush);
            return new LRESULT(1);
        });
        target.SystemBackdrop = new Windows.UI.Composition.Compositor().CreateColorBrush(Windows.UI.Color.FromArgb(0, 0, 0, 0));
    }

    protected override void OnTargetDisconnected(Microsoft.UI.Composition.ICompositionSupportsSystemBackdrop target)
    {
        base.OnTargetDisconnected(target);
        target.SystemBackdrop = null;
        hook?.Dispose();
    }

    private static void Clear(HWND window)
    {
        using var nowhere = PInvoke.CreateRectRgn_SafeHandle(-2, -2, -1, -1);
        PInvoke.DwmExtendFrameIntoClientArea(window, default);
        PInvoke.DwmEnableBlurBehindWindow(window, new DWM_BLURBEHIND
        {
            dwFlags = PInvoke.DWM_BB_ENABLE | PInvoke.DWM_BB_BLURREGION, fEnable = true,
            hRgnBlur = new Windows.Win32.Graphics.Gdi.HRGN(nowhere.DangerousGetHandle()),
        });
    }

    /// <summary>Windows.UI.Composition은 이 스레드에 시스템 대기열이 있어야 만들 수 있다.</summary>
    private sealed partial class WindowsQueue
    {
        private nint controller;

        internal void Ensure()
        {
            if (controller != 0 || Windows.System.DispatcherQueue.GetForCurrentThread() is not null) return;
            // 이 스레드(2), COM은 이미 준비됨(0)
            Marshal.ThrowExceptionForHR(CreateDispatcherQueueController(new Options { Size = 12, Thread = 2, Apartment = 0 }, out controller));
        }

        private struct Options
        {
            public int Size, Thread, Apartment;
        }

        [LibraryImport("CoreMessaging.dll")]
        private static partial int CreateDispatcherQueueController(Options options, out nint controller);
    }
}
