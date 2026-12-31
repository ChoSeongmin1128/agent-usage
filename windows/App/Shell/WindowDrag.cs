using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Windows.Graphics;
using Windows.Win32;
using Windows.Win32.UI.WindowsAndMessaging;

namespace AgentUsage;

/// <summary>
/// 내용을 잡고 끌어 창을 옮긴다. 버튼 위에서 시작해도 된다.
/// 시스템이 끌기로 보는 거리만큼 움직이기 전에는 그냥 누른 것이다.
/// </summary>
internal sealed class WindowDrag(AppWindow window)
{
    private (System.Drawing.Point Cursor, PointInt32 Window)? pressed;

    internal bool IsMoving { get; private set; }

    /// <summary>끌던 것을 놓은 뒤</summary>
    internal event Action? Finished;

    /// <summary>내용을 바꾸면 앞의 내용에서 누르고 있던 것은 잊는다.</summary>
    internal void Follow(UIElement content)
    {
        pressed = null;
        // 버튼은 누른 것을 가져가 위로 알리지 않으므로 가져간 것까지 받는다.
        content.AddHandler(UIElement.PointerPressedEvent, new PointerEventHandler(Press), handledEventsToo: true);
        content.AddHandler(UIElement.PointerMovedEvent, new PointerEventHandler(Move), handledEventsToo: true);
        content.AddHandler(UIElement.PointerReleasedEvent, new PointerEventHandler(Release), handledEventsToo: true);
        content.PointerCaptureLost += (_, lost) =>
        {
            // 끌기 시작하며 버튼에서 넘겨받을 때도 버튼의 것이 여기까지 온다.
            if (ReferenceEquals(lost.OriginalSource, content)) Finish();
        };
    }

    /// <summary>창이 닫혔다. 놓은 것이 오지 않는다.</summary>
    internal void Forget() => pressed = null;

    private void Press(object sender, PointerRoutedEventArgs pointer)
    {
        var content = (UIElement)sender;
        var isGrab = pointer.GetCurrentPoint(content).Properties.IsLeftButtonPressed && !Path(pointer, content).Any(element => element is ScrollBar or Slider);
        pressed = isGrab && PInvoke.GetCursorPos(out var cursor) ? (cursor, window.Position) : null;
    }

    private void Move(object sender, PointerRoutedEventArgs pointer)
    {
        // 창 밖에서 놓으면 놓은 것이 오지 않는다.
        if (!pointer.GetCurrentPoint((UIElement)sender).Properties.IsLeftButtonPressed) pressed = null;
        if (pressed is not { } from || !PInvoke.GetCursorPos(out var cursor)) return;
        var (x, y) = (cursor.X - from.Cursor.X, cursor.Y - from.Cursor.Y);
        if (!IsMoving)
        {
            if (Math.Abs(x) <= PInvoke.GetSystemMetrics(SYSTEM_METRICS_INDEX.SM_CXDRAG) && Math.Abs(y) <= PInvoke.GetSystemMetrics(SYSTEM_METRICS_INDEX.SM_CYDRAG)) return;
            var content = (UIElement)sender;
            // 버튼이 놓치면 눌린 것이 풀려, 놓아도 버튼이 하는 일을 하지 않는다.
            foreach (var element in Path(pointer, content)) element.ReleasePointerCaptures();
            IsMoving = content.CapturePointer(pointer.Pointer);
            if (!IsMoving)
            {
                pressed = null;
                return;
            }
        }
        window.Move(new(from.Window.X + x, from.Window.Y + y));
    }

    private void Release(object sender, PointerRoutedEventArgs pointer)
    {
        pressed = null;
        if (IsMoving) ((UIElement)sender).ReleasePointerCapture(pointer.Pointer);
    }

    private void Finish()
    {
        pressed = null;
        if (!IsMoving) return;
        IsMoving = false;
        Finished?.Invoke();
    }

    /// <summary>누른 곳부터 내용의 바로 아래까지</summary>
    private static IEnumerable<UIElement> Path(PointerRoutedEventArgs pointer, UIElement content)
    {
        for (var element = pointer.OriginalSource as DependencyObject; element is not null && element != content; element = VisualTreeHelper.GetParent(element))
            if (element is UIElement one) yield return one;
    }
}
