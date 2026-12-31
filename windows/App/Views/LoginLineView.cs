using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using static AgentUsage.Layout;

namespace AgentUsage;

/// <summary>계정 표의 줄 안에서 하는 로그인. 끝나면 그 자리가 계정이 된다.</summary>
/// <param name="name">다시 로그인하는 계정의 이름. 새 계정이면 null이다.</param>
internal sealed class LoginLineView(LoginLine line, string? name, Look look, AccountLogins? logins)
{
    /// <summary>코드를 넣는 칸을 가리키는 값. 넣을 것이 없으면 null이다.</summary>
    internal static string? CodePlace(LoginLine line) => line is { Step: LoginStep.Waiting, NeedsCode: true, IsOpen: true } ? "code:" + line.Id : null;

    private Service Service => line.Service;
    private readonly SignInText text = UsageRules.SignInText(line, name);
    private bool IsBusy => line.Step == LoginStep.Waiting ? line.IsOpen : line.IsRunning;

    internal FrameworkElement Make()
    {
        var detail = look.Write(text.Detail, TextSize.Detail, line.Step == LoginStep.Failed ? look.Warning : look.Label);
        (detail.TextWrapping, detail.MaxLines) = (TextWrapping.Wrap, 2);
        var words = Column(1, look.Write(text.Title, TextSize.Row, weight: FontWeights.Medium), detail).With(column => column.VerticalAlignment = VerticalAlignment.Center);
        var close = look.Flat(new FontIcon { Glyph = "\uE711", FontSize = 11, Foreground = look.Label }, new Thickness(7), Corner.Chip);
        AutomationProperties.SetName(close, Say($"{text.Title} 취소", $"Cancel {text.Title}"));
        ToolTipService.SetToolTip(close, Say("취소", "Cancel"));
        close.Click += (_, _) => logins?.Cancel(Service);
        var buttons = Row(6, [.. Buttons(), close]).With(row => row.VerticalAlignment = VerticalAlignment.Center);
        var ring = IsBusy ? look.BusyRing(Service, AccountsView.RingSize) : look.AccountRing(Service, null, AccountsView.RingSize);
        var first = Layout.Columns(AccountsView.Gap, (AccountsView.RingSize, ring), (null, words), (0, buttons)).With(grid => (grid.MinHeight, grid.Padding) = (AccountsView.RowHeight, new Thickness(0, 8, 0, 8)));
        var more = line.Step == LoginStep.Choosing ? Ways() : CodePlace(line) is not null ? Code() : null;
        return Column(4, first, more).With(column => column.Padding = new Thickness(Edge.Side, 0, Edge.Side, more is null ? 0 : 12));
    }

    private IEnumerable<UIElement> Buttons()
    {
        if (line.Step == LoginStep.Failed)
        {
            if (Others() is { } others) yield return others;
            yield return ConnectionLine.Button(Say("다시 시도", "Try Again"), Say($"{text.Title} 다시 시도", $"{text.Title}, try again"), isProminent: true, () => logins?.Retry(Service));
        }
        if (line.Step != LoginStep.Waiting) yield break;
        if (Others() is { } other) yield return other;
        var icon = new FontIcon { Glyph = "\uE71B", FontSize = 13 };
        var copy = ConnectionLine.Button("", Say("로그인 링크 복사", "Copy sign-in link"), isProminent: false, () => logins?.CopyLink(Service));
        copy.Content = icon;
        ToolTipService.SetToolTip(copy, Say("링크 복사. 다른 브라우저나 프로필에서 열 수 있습니다.", "Copy link. You can open it in another browser or profile."));
        copy.Click += (_, _) =>
        {
            icon.Glyph = "\uE73E";
            AutomationProperties.SetName(copy, Say("로그인 링크 복사함", "Copied the sign-in link"));
            ToolTipService.SetToolTip(copy, Say("복사함", "Copied"));
        };
        yield return copy;
        var title = line.IsOpen ? Say("다시 열기", "Open Again") : Say("브라우저 열기", "Open Browser");
        yield return ConnectionLine.Button(title, title, isProminent: !line.IsOpen, () => logins?.OpenBrowser(Service));
    }

    /// <summary>다른 방법이 하나뿐이면 그것을 바로 고른다.</summary>
    private HyperlinkButton? Others()
    {
        var ways = line.Ways.Where(way => way != LoginWay.Cli).ToList();
        if (ways.Count == 0) return null;
        var button = new HyperlinkButton { Content = ways.Count == 1 ? TitleOf(ways[0]) : Say("다른 방법", "Other Ways"), FontSize = TextSize.Detail, Padding = new Thickness(6, 3, 6, 4), Foreground = look.Label };
        button.Click += (_, _) =>
        {
            if (ways.Count == 1) logins?.Choose(Service, ways[0]); else logins?.ShowWays(Service);
        };
        return button;
    }

    private Grid Ways() => Layout.Columns(8, line.Ways.Select(way => ((double?)null, (UIElement?)new Button
    {
        Content = Column(6, new FontIcon { Glyph = GlyphOf(way), FontSize = 18 }, look.Write(TitleOf(way), TextSize.Detail).With(text => text.HorizontalAlignment = HorizontalAlignment.Center)),
        HorizontalAlignment = HorizontalAlignment.Stretch, Height = 64, Padding = new Thickness(2),
    }.With(button =>
    {
        AutomationProperties.SetName(button, TitleOf(way));
        ToolTipService.SetToolTip(button, HelpOf(way));
        button.Click += (_, _) => logins?.Choose(Service, way);
    }))));

    private Grid Code()
    {
        var box = new TextBox { PlaceholderText = Say("코드", "Code"), FontSize = TextSize.Body, Tag = CodePlace(line) };
        AutomationProperties.SetName(box, Say("코드", "Code"));
        void Send()
        {
            var code = box.Text;
            box.Text = "";
            logins?.Send(Service, code);
        }
        box.KeyDown += (_, key) =>
        {
            if (key.Key == Windows.System.VirtualKey.Enter) Send();
        };
        var button = ConnectionLine.Button(Say("확인", "OK"), Say("코드 확인", "Submit code"), isProminent: false, Send);
        button.IsEnabled = false;
        box.TextChanged += (_, _) => button.IsEnabled = box.Text.Trim().Length > 0;
        return Layout.Columns(6, (null, box), (0, button)).With(grid => grid.Margin = new Thickness(AccountsView.RingSize + AccountsView.Gap, 0, 0, 0));
    }

    private static string TitleOf(LoginWay way) => way switch
    {
        LoginWay.Cli => Say("브라우저로 로그인", "Use Your Browser"),
        LoginWay.Web => Say("앱에서 로그인", "Sign In in the App"),
        LoginWay.SessionKey => Say("세션 키 입력", "Enter Session Key"),
        _ => Say("폴더에서 추가", "Add from a Folder"),
    };

    private static string HelpOf(LoginWay way) => way switch
    {
        LoginWay.Cli => Say("Claude Code로 새로 로그인합니다.", "Signs in with Claude Code."),
        LoginWay.Web => Say("이 앱의 창에서 claude.ai에 로그인합니다.", "Signs in to claude.ai in a window of this app."),
        LoginWay.SessionKey => Say("claude.ai 쿠키의 sessionKey 값을 넣습니다.", "Uses the sessionKey value from your claude.ai cookies."),
        _ => Say("다른 폴더에 있는 CLI 로그인을 추가합니다.", "Adds a CLI login from another folder."),
    };

    private static string GlyphOf(LoginWay way) => way switch
    {
        LoginWay.Cli => "\uE774",
        LoginWay.Web => "\uE737",
        LoginWay.SessionKey => "\uE8D7",
        _ => "\uE8B7",
    };
}
