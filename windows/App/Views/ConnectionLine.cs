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
    internal static Grid Make(Look look, Service service, Action connect, Action? hide = null, bool isProminent = true, bool isShort = false) =>
        Make(look, service, service.DisplayName(), Say("로그인 안 됨", "Not signed in"), Say("로그인", "Sign In"), connect, hide, isProminent, isShort);

    /// <param name="hide">숨길 수 있을 때만 있다.</param>
    /// <param name="isShort">상태를 이름 옆에 써서 한 줄로 줄인다.</param>
    /// <param name="names">줄인 이름 대신 도움말과 소리로 알릴 이름</param>
    internal static Grid Make(
        Look look, Service service, string title, string detail, string action, Action connect, Action? hide, bool isProminent = true, bool isShort = false,
        IReadOnlyList<string>? names = null)
    {
        var (help, spoken) = (string.Join('\n', names ?? [title]), string.Join(", ", names ?? [title]));
        var buttons = Row(4, Button(action, $"{spoken}, {action}", isProminent, connect), hide is null ? null : Button(Say("숨기기", "Hide"), Say($"{spoken} 숨기기", $"Hide {spoken}"), isProminent: false, hide));
        // 글에는 키보드로 갈 수 없어 이름을 줄였으면 단추에도 붙인다.
        if (help != title)
        {
            foreach (var button in buttons.Children) ToolTipService.SetToolTip(button, help);
        }
        var (name, state) = (look.Write(title, isShort ? TextSize.Detail : TextSize.Body, weight: FontWeights.Medium), look.Write(detail, TextSize.Metadata, look.Label));
        if (isShort)
        {
            foreach (var button in buttons.Children.Cast<Button>()) (button.FontSize, button.Padding) = (TextSize.Metadata, new Thickness(8, 2, 8, 3));
            ToolTipService.SetToolTip(name, help);
            return Layout.Columns(4, (0, look.Logo(service, 14)), (null, Layout.Pair(10, name, state)), (0, buttons)).With(line => (line.Height, line.Padding) = (30, new Thickness(6, 0, 6, 0)));
        }
        var text = Column(1, name, state);
        text.VerticalAlignment = VerticalAlignment.Center;
        ToolTipService.SetToolTip(text, help);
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
