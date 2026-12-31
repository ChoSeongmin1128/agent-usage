using Microsoft.UI.Xaml;
using Windows.Foundation;

namespace AgentUsage;

/// <summary>같은 내용을 자세한 것부터 담아 두면, 주어진 폭에 들어가는 첫 번째 것만 보인다.</summary>
internal sealed partial class FirstFitting : Microsoft.UI.Xaml.Controls.Panel
{
    /// <summary>보이는 것. 아무것도 들어가지 않으면 null이다.</summary>
    internal UIElement? Shown { get; private set; }

    protected override Size MeasureOverride(Size available)
    {
        foreach (var child in Children) child.Measure(new(double.PositiveInfinity, available.Height));
        Shown = Children.FirstOrDefault(child => child.DesiredSize.Width <= available.Width);
        return Shown?.DesiredSize ?? default;
    }

    protected override Size ArrangeOverride(Size final)
    {
        // 자리를 주지 않은 것은 모두 잘려 보이지 않는다.
        foreach (var child in Children) child.Arrange(child == Shown ? new(default, final) : default);
        return final;
    }
}
