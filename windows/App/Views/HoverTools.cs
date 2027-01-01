using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace AgentUsage;

/// <summary>마우스를 올리거나 키보드로 왔을 때만 버튼을 보인다.</summary>
internal sealed class HoverTools
{
    private readonly Action<bool> show;
    private bool isPointerOver;
    private bool hasKeyboard;
    private bool isHeld;

    /// <param name="area">키보드로 여기에 오면 버튼을 보인다.</param>
    internal HoverTools(UIElement area, Action<bool> show)
    {
        this.show = show;
        area.GotFocus += (_, focus) => HasKeyboard = focus.OriginalSource is Control { FocusState: FocusState.Keyboard };
        area.LostFocus += (_, _) => HasKeyboard = false;
        Update();
    }

    /// <summary>내용 위에 겹쳐 놓는 버튼 줄. 창 크기가 바뀌지 않는다.</summary>
    internal static Grid Overlay(Look look, UIElement? left, UIElement right) =>
        Layout.Columns(0, (0, left is null ? null : Raised(look, left)), (null, null), (0, Raised(look, right)))
            .With(line => line.VerticalAlignment = VerticalAlignment.Top);

    internal bool IsPointerOver
    {
        set
        {
            isPointerOver = value;
            Update();
        }
    }

    /// <summary>버튼에 딸린 창이 떠 있는지. 마우스가 그리로 옮겨 가도 버튼은 남는다.</summary>
    internal bool IsHeld
    {
        set
        {
            isHeld = value;
            Update();
        }
    }

    private bool HasKeyboard
    {
        set
        {
            hasKeyboard = value;
            Update();
        }
    }

    private void Update() => show(isPointerOver || hasKeyboard || isHeld);

    /// <summary>창의 배경이 비쳐도 버튼은 읽히게 불투명한 바탕을 둔다.</summary>
    private static Border Raised(Look look, UIElement tools) => new()
    {
        Background = look.Surface, CornerRadius = new CornerRadius(7),
        Child = new Border { Background = look.Fill(0.1), CornerRadius = new CornerRadius(7), Padding = new Thickness(2, 1, 2, 1), Child = tools },
    };
}
