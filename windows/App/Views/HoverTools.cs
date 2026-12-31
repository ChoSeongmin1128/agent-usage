using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace AgentUsage;

/// <summary>마우스를 올리거나 키보드로 왔을 때만 보이는 버튼 줄. 내용 위에 겹쳐 놓아 창 크기가 바뀌지 않는다.</summary>
internal sealed class HoverTools
{
    private bool isPointerOver;
    private bool hasKeyboard;
    private bool isHeld;

    internal HoverTools(Look look, UIElement? left, UIElement right)
    {
        View = Layout.Columns(0, (0, left is null ? null : Raised(look, left)), (null, null), (0, Raised(look, right)));
        (View.VerticalAlignment, View.Margin) = (VerticalAlignment.Top, new Thickness(6, 4, 6, 0));
        View.GotFocus += (_, focus) => HasKeyboard = focus.OriginalSource is Control { FocusState: FocusState.Keyboard };
        View.LostFocus += (_, _) => HasKeyboard = false;
        Update();
    }

    internal Grid View { get; }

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

    /// <summary>없애지 않고 비치게만 해야 키보드로 옮겨 올 수 있다.</summary>
    private void Update()
    {
        var isShown = isPointerOver || hasKeyboard || isHeld;
        (View.Opacity, View.IsHitTestVisible) = (isShown ? 1 : 0, isShown);
    }

    /// <summary>창의 배경이 비쳐도 버튼은 읽히게 불투명한 바탕을 둔다.</summary>
    private static Border Raised(Look look, UIElement tools) => new()
    {
        Background = look.Surface, CornerRadius = new CornerRadius(7),
        Child = new Border { Background = look.Fill(0.1), CornerRadius = new CornerRadius(7), Padding = new Thickness(2, 1, 2, 1), Child = tools },
    };
}
