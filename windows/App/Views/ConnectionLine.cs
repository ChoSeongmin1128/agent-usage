using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using static AgentUsage.Layout;

namespace AgentUsage;

/// <summary>연결하면 사용량이 나올 서비스나 계정 한 줄. 팝오버와 설정이 함께 쓴다.</summary>
internal static class ConnectionLine
{
    /// <summary>찾은 로그인이 없는 서비스</summary>
    internal static Grid Make(Look look, Service service, Action connect, Action? hide = null, bool isProminent = true) =>
        Make(look, service, service.DisplayName(), Say("로그인 안 됨", "Not signed in"), Say("로그인", "Sign In"), connect, hide, isProminent);

    /// <param name="hide">숨길 수 있을 때만 있다.</param>
    internal static Grid Make(
        Look look, Service service, string title, string detail, string action, Action connect, Action? hide, bool isProminent = true)
    {
        var text = Column(1, look.Write(title, TextSize.Body, weight: FontWeights.Medium), look.Write(detail, TextSize.Metadata, look.Label));
        text.VerticalAlignment = VerticalAlignment.Center;
        ToolTipService.SetToolTip(text, title);
        var buttons = Row(4, Button(action, $"{title}, {action}", isProminent, connect), hide is null ? null : Button(Say("숨기기", "Hide"), Say($"{title} 숨기기", $"Hide {title}"), isProminent: false, hide));
        return Layout.Columns(8, (0, look.Logo(service, 18)), (null, text), (0, buttons)).With(line => line.Height = 44);
    }

    internal static Button Button(string title, string name, bool isProminent, Action action) => new Button
    {
        Content = title, FontSize = TextSize.Detail, Padding = new Thickness(9, 3, 9, 4), MinHeight = 0, VerticalAlignment = VerticalAlignment.Center,
    }.With(button =>
    {
        if (isProminent) button.Style = (Style)Application.Current.Resources["AccentButtonStyle"];
        button.Click += (_, _) => action();
        AutomationProperties.SetName(button, name);
    });
}
