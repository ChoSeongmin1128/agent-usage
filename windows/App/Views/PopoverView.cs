using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Windows.System;
using static AgentUsage.Layout;

namespace AgentUsage;

/// <summary>팝오버에 보일 것</summary>
/// <param name="Missing">찾은 로그인이 없는 서비스</param>
/// <param name="OpensAtLogin">자동 시작. 처음 켰을 때만 있다.</param>
internal sealed record PopoverContent(
    IReadOnlyList<AccountRow> Rows, AppPreferences Preferences, Service Service, bool IsDetached,
    IReadOnlyDictionary<Service, ServiceIssue> Issues, IReadOnlyList<Service> Missing, bool? OpensAtLogin = null);

/// <param name="Close">떼어 낸 창을 닫는다.</param>
/// <param name="HoldDrawing">딸린 창이 떠 있는 동안 참으로 부른다. 다시 그리면 그 창이 닫힌다.</param>
internal sealed record PopoverActions(
    Action Refresh, Action<Account> Select, Action<Service> ShowService, Action OpenSettings, Action OpenAccounts, Action Detach, Action Close,
    Func<int> Opacity, Action<int> SetOpacity, Action<bool> HoldDrawing, ConnectionActions Connections);

/// <summary>연결할 것과 처음 켰을 때의 단추가 하는 일</summary>
/// <param name="Fix">계정이 멈춘 까닭을 푼다.</param>
internal sealed record ConnectionActions(
    Action<Service> SignIn, Action<Service> HideService, Action<AccountRow> Fix, Action<Account> HideAccount,
    Action<bool> SetOpensAtLogin, Action OpenPreferences);

/// <summary>작업 표시줄의 숫자를 누르면 나오는 화면. 모양만 프리셋마다 다르고 보이는 한도와 시각 형식은 같다.</summary>
internal sealed class PopoverView(PopoverContent content, Look look, PopoverActions actions, double maximumListHeight)
{
    private const double CellWidth = 92;
    /// <summary>작업 표시줄(48), 위아래 간격(24), 여백(24), 장애 한 줄(28), 버튼 줄(42)처럼 스크롤되지 않는 것의 높이</summary>
    internal const double FixedHeight = 166;

    private readonly AppPreferences preferences = content.Preferences;
    /// <summary>보일 값이 있는 계정</summary>
    private readonly IReadOnlyList<AccountRow> rows = [.. content.Rows.Where(row => !row.NeedsConnecting)];
    /// <summary>로그인하거나 허용해야 새 값을 읽는 계정</summary>
    private readonly IReadOnlyList<AccountRow> stopped = [.. content.Rows.Where(row => row.Fix is not null)];
    private readonly IReadOnlyList<Service> services =
        [.. Services.All.Where(service => content.Rows.Any(row => row.Account.Service == service && !row.NeedsConnecting))];

    private bool HasConnections => stopped.Count > 0 || content.Missing.Count > 0;

    private bool IsRegular => preferences.PopoverPreset == PopoverPreset.Regular;
    private Service Shown => services.Contains(content.Service) || services.Count == 0 ? content.Service : services[0];
    private string Unit => preferences.Measure == Measure.Remaining ? Say("남음", "left") : Say("사용", "used");

    /// <summary>떼어 낸 창은 늘 떠 있으므로 계정과 사용량만 남기고, 버튼은 마우스를 올릴 때 겹쳐 보인다.</summary>
    private bool IsBare => content.IsDetached && rows.Count > 0;
    /// <summary>하나뿐이면 구별할 것이 없다. 보일 값이 하나도 없으면 빈 창이 되지 않게 이름이라도 남긴다.</summary>
    private bool ShowsNames => !IsBare || content.Rows.Count > 1 || rows is [{ Gauges.Count: 0, Extras.Count: 0, Note: null }];
    private bool ShowsLogos => !IsBare || content.Rows.Select(row => row.Account.Service).Distinct().Count() > 1;
    private bool HasTabs => preferences.PopoverPreset is PopoverPreset.Compact or PopoverPreset.Regular;

    private HoverTools? tools;

    /// <summary>마우스가 창 위에 있는지</summary>
    internal bool IsPointerOver
    {
        set
        {
            if (tools is not null) tools.IsPointerOver = value;
        }
    }

    internal FrameworkElement Make()
    {
        var view = Column(0, Parts()).With(panel =>
        {
            panel.Width = Width - 24;
            panel.Margin = new Thickness(12);
            panel.RequestedTheme = look.Theme;
        });
        if (!IsBare) return Column(0, view, Footer()).With(all => all.RequestedTheme = look.Theme);
        tools = new HoverTools(look, HasTabs && services.Count > 1 ? Tabs() : null, Toolbar());
        var layers = new Grid { RequestedTheme = look.Theme };
        layers.Children.Add(view);
        layers.Children.Add(tools.View);
        return layers;
    }

    private IEnumerable<UIElement?> Parts()
    {
        if (rows.Count == 0)
            return [look.Write(HasConnections ? Say("쓰는 서비스에 로그인", "Sign in to the services you use") : Say("보이는 계정 없음", "No accounts shown"), TextSize.Body, weight: FontWeights.SemiBold).With(title => title.Margin = new Thickness(0, 0, 0, 8)), Scrolling(HasConnections ? null : Empty())];
        return preferences.PopoverPreset switch
        {
            PopoverPreset.Continuous =>
                [.. Notices(services), Scrolling(List(rows, ShowsLogos), services)],
            PopoverPreset.Table => [.. Notices(services), .. Table()],
            // 고르는 아이콘이 숨은 동안에는 계정 앞에 어느 서비스인지 보인다.
            _ =>
            [
                .. Notices([Shown]),
                Scrolling(List([.. rows.Where(row => row.Account.Service == Shown)], IsBare && ShowsLogos), [Shown]),
            ],
        };
    }

    internal double Width => preferences.PopoverPreset switch
    {
        PopoverPreset.Regular => 330,
        PopoverPreset.Table when rows.Count > 0 => Math.Max(IsBare && !HasConnections ? 0 : 330, NameWidth + Columns.Count * CellWidth + 36),
        // 연결할 것의 단추 두 개가 들어가는 너비
        _ => HasConnections || content.OpensAtLogin is not null ? 330 : 310,
    };

    // 버튼 줄

    /// <summary>창의 맨 아래. 누른 숫자 바로 위라 마우스에서 가장 가깝다.</summary>
    private Border Footer() => new()
    {
        Background = look.Footer, BorderBrush = look.Line, BorderThickness = new Thickness(0, 1, 0, 0), Padding = new Thickness(12, 6, 8, 6),
        Child = Layout.Columns(8, (null, rows.Count == 0 ? null : HasTabs ? Tabs() : look.Write(Say("모든 계정", "All Accounts"), TextSize.Body, weight: FontWeights.SemiBold)), (0, Toolbar())),
    };

    private StackPanel Toolbar() => Row(
        2, Tool("\uE72C", Say("새로고침", "Refresh"), actions.Refresh, VirtualKey.R), content.IsDetached ? OpacityTool() : null,
        content.IsDetached ? null : Tool("\uE8A7", Say("떼어 내기", "Detach"), actions.Detach),
        Tool("\uE713", Say("설정", "Settings"), actions.OpenSettings, (VirtualKey)188),
        content.IsDetached ? Tool("\uE711", Say("닫기", "Close"), actions.Close) : null);

    /// <summary>떼어 낸 창에만 있다. 누르면 막대가 뜨고, 움직이는 대로 창이 비친다.</summary>
    private Button OpacityTool()
    {
        var value = look.Write($"{actions.Opacity()}%").With(text => (text.Width, text.TextAlignment) = (36, TextAlignment.Right));
        var slider = SettingsParts.Opacity(actions.Opacity(), percent =>
        {
            value.Text = $"{percent}%";
            actions.SetOpacity(percent);
        });
        AutomationProperties.SetName(slider, Say("불투명도", "Opacity"));
        // 창이 막대보다 작을 수 있어 창 밖까지 나가게 한다.
        var flyout = new Flyout { Content = Row(10, look.Write(Say("불투명도", "Opacity")), slider, value), ShouldConstrainToRootBounds = false, Placement = FlyoutPlacementMode.Bottom };
        // 불투명도만 바뀌면 다시 그리지 않으므로 설정에서 바꾼 값을 열 때 맞춘다.
        flyout.Opening += (_, _) => slider.Value = actions.Opacity();
        flyout.Opened += (_, _) => Hold(true);
        flyout.Closed += (_, _) => Hold(false);
        return Tool("\uEB42", Say("불투명도", "Opacity"), () => { }).With(button => button.Flyout = flyout);
    }

    private void Hold(bool isHeld)
    {
        if (tools is not null) tools.IsHeld = isHeld;
        actions.HoldDrawing(isHeld);
    }

    private Button Tool(string symbol, string name, Action action, VirtualKey? shortcut = null) => look.Flat(
        new FontIcon { Glyph = symbol, FontSize = 13, Foreground = look.Label }, new Thickness(6), Corner.Button).With(button =>
    {
        button.Click += (_, _) => action();
        AutomationProperties.SetName(button, name);
        AutomationProperties.SetAutomationId(button, name);
        ToolTipService.SetToolTip(button, name);
        if (shortcut is not { } key) return;
        var accelerator = new KeyboardAccelerator { Key = key, Modifiers = VirtualKeyModifiers.Control };
        accelerator.Invoked += (_, pressed) =>
        {
            pressed.Handled = true;
            action();
        };
        button.KeyboardAcceleratorPlacementMode = KeyboardAcceleratorPlacementMode.Hidden;
        button.KeyboardAccelerators.Add(accelerator);
    });

    private StackPanel Tabs() => Row(4, services.Select(service => look.Flat(
        look.Logo(service), new Thickness(5), Corner.Button, look.Fill(service == Shown ? 0.14 : 0)).With(button =>
    {
        button.Click += (_, _) => actions.ShowService(service);
        AutomationProperties.SetName(button, service == Shown ? Say($"{service.DisplayName()}, 선택됨", $"{service.DisplayName()}, selected") : service.DisplayName());
        AutomationProperties.SetAutomationId(button, "service:" + service.Key());
        ToolTipService.SetToolTip(button, service.DisplayName());
    })));

    private IEnumerable<UIElement> Notices(IEnumerable<Service> services) => IsBare ? [] : Issues(services, new Thickness(0, 0, 0, 8));

    /// <summary>장애가 있을 때만 나온다. 누르면 상태 페이지를 연다.</summary>
    private IEnumerable<UIElement> Issues(IEnumerable<Service> services, Thickness margin) =>
        from service in services
        where content.Issues.ContainsKey(service)
        let issue = content.Issues[service]
        select new HyperlinkButton
        {
            NavigateUri = new Uri(issue.Page), Padding = new Thickness(0), Margin = margin,
            Content = look.Issue(service, issue, 12), HorizontalContentAlignment = HorizontalAlignment.Left,
        }.With(link => ToolTipService.SetToolTip(link, issue.Summary));

    // 연결할 것

    /// <summary>로그인하면 새 값이 나올 것</summary>
    private IEnumerable<UIElement> Connections()
    {
        if (HasConnections && rows.Count > 0) yield return Divider(8).With(line => line.Margin = new Thickness(0, 8, 0, 0));
        foreach (var service in Services.All)
        {
            foreach (var row in stopped.Where(row => row.Account.Service == service))
            {
                // 값이 있는 계정은 쓰던 것이라 실수로 숨기지 않게 한다.
                yield return ConnectionLine.Make(
                    look, service, row.Account.Name, row.Status, row.Fix!.Title, () => actions.Connections.Fix(row),
                    row.NeedsConnecting ? () => actions.Connections.HideAccount(row.Account) : null);
            }
            if (content.Missing.Contains(service))
                yield return ConnectionLine.Make(look, service, () => actions.Connections.SignIn(service), () => actions.Connections.HideService(service));
        }
    }

    private IEnumerable<UIElement> Welcome()
    {
        if (content.OpensAtLogin is not { } opensAtLogin) yield break;
        yield return Divider(8);
        var toggle = SettingsParts.Switch(opensAtLogin, actions.Connections.SetOpensAtLogin);
        AutomationProperties.SetName(toggle, Say("Windows에 로그인하면 자동 시작", "Open when you sign in to Windows"));
        yield return Layout.Columns(8, (null, look.Write(Say("Windows에 로그인하면 자동 시작", "Open when you sign in to Windows"), TextSize.Body)), (0, toggle));
        // 새 트레이 아이콘은 숨겨진 아이콘 창에 들어간다.
        var hint = look.Write(preferences.ShowsBar && rows.Any(row => row.IsInMenuBar) ? Say("작업 표시줄의 숫자를 누르면\n언제든 이 화면이 열립니다.", "Click the taskbar numbers\nto open this anytime.")
            : Say("작업 표시줄 오른쪽의 ^ 안에\n이 앱의 아이콘이 있습니다.", "The app icon is under ^\nin the taskbar."), TextSize.Metadata, look.Label);
        yield return Layout.Columns(8, (null, hint), (0, ConnectionLine.Button(Say("모양과 알림 고르기", "Choose Style and Alerts"), Say("모양과 알림 고르기", "Choose Style and Alerts"), isProminent: false, actions.Connections.OpenPreferences)));
    }

    private StackPanel Empty() => Column(
        8, look.Write(Say("설정의 계정 화면에서 보일 계정을 고를 수 있습니다.", "Choose which accounts to show under Accounts in Settings."), TextSize.Body, look.Label).With(text =>
        {
            text.TextWrapping = TextWrapping.Wrap;
            text.TextTrimming = TextTrimming.None;
        }),
        new Button { Content = Say("계정 화면 열기", "Open Accounts") }.With(button => button.Click += (_, _) => actions.OpenAccounts()));

    /// <summary>사용량과 그 아래의 연결할 것. 화면보다 길 때만 스크롤된다.</summary>
    /// <param name="services">떼어 낸 창에서 장애를 알릴 서비스. 위에 두면 겹쳐 나오는 단추에 가린다.</param>
    private ScrollViewer Scrolling(UIElement? limits, IEnumerable<Service>? services = null) => new()
    {
        Content = Column(0, [limits, .. IsBare ? Issues(services ?? [], new Thickness(0, 8, 0, 0)) : [], .. Connections(), .. Welcome()]), MaxHeight = maximumListHeight, HorizontalScrollMode = ScrollMode.Disabled,
        VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
    };

    // 계정을 위에서 아래로

    private StackPanel List(IReadOnlyList<AccountRow> rows, bool showsLogo) => Column(0, rows.SelectMany((row, index) => new UIElement?[]
    {
        index > 0 ? Divider(6) : null,
        ShowsNames
            ? Layout.Columns(5, (0, showsLogo ? look.Logo(row.Account.Service, 14) : null), (null, Chip(row)), (0, Note(row))).With(line => line.Margin = new Thickness(0, 0, 0, 2))
            : Note(row)?.With(note => note.Margin = new Thickness(6, 0, 0, 2)),
        Column(IsRegular ? 6 : 0, [.. row.Gauges.Select(gauge => IsRegular ? Regular(gauge) : Compact(gauge)), .. row.Extras.Select(Extra)])
            .With(limits => limits.Margin = new Thickness(6, 0, 0, 0)),
    }));

    private Border Divider(double margin) => new() { Height = 1, Background = look.Line, Margin = new Thickness(0, margin, 0, margin) };

    /// <summary>계정 이름. 누르면 작업 표시줄에 그 계정을 보인다.</summary>
    private Button Chip(AccountRow row) => look.Flat(
        look.Write(row.Account.Name, TextSize.Detail, weight: row.IsInMenuBar ? FontWeights.SemiBold : FontWeights.Medium),
        new Thickness(6, 1, 6, 2), Corner.Chip, look.Fill(row.IsInMenuBar ? 0.2 : 0.06)).With(button => Selects(button, row, row.Account.Name));

    /// <summary>이름이 잘려도 어느 계정인지 알 수 있게 도움말에 이름을 모두 쓴다.</summary>
    private void Selects(Button button, AccountRow row, string spoken)
    {
        button.Click += (_, _) => actions.Select(row.Account);
        AutomationProperties.SetName(button, row.IsInMenuBar ? spoken + Say(", 작업 표시줄에 보임", ", shown in the taskbar") : spoken);
        AutomationProperties.SetAutomationId(button, "account:" + row.Account.Id);
        ToolTipService.SetToolTip(button, $"{row.Account.Name}\n{(row.IsInMenuBar ? Say("작업 표시줄에 보이는 계정", "Shown in the taskbar") : Say("작업 표시줄에 이 계정을 보이기", "Show this account in the taskbar"))}");
    }

    private TextBlock? Note(AccountRow row) => row.Note is { } note ? look.Write(note, TextSize.Metadata, look.Label) : null;

    private FrameworkElement Compact(Gauge gauge) => Layout.Columns(
        8, (null, Row(4, look.Write(gauge.ShortTitle, TextSize.Detail, weight: FontWeights.Medium), gauge.Reset is { } reset ? look.Write(reset, TextSize.Metadata, look.Label) : null)),
        (72, look.Meter(gauge, 72)),
        (68, Layout.Columns(4, (null, look.Percent(gauge).With(text => text.HorizontalAlignment = HorizontalAlignment.Right)), (0, look.Write(Unit, TextSize.Metadata, look.Label)))))
        .With(line => line.Height = 21);

    private FrameworkElement Regular(Gauge gauge) => Column(
        2, Layout.Columns(4, (null, look.Write(gauge.ShortTitle, TextSize.Body, look.Label, FontWeights.Medium)), (0, look.Percent(gauge, 16)), (0, look.Write(Unit, TextSize.Metadata, look.Label))),
        look.Meter(gauge, Width - 30, 6),
        gauge.Remaining is { } remaining
            ? Row(4, look.Write(Say($"{remaining} 뒤", $"in {remaining}"), TextSize.Detail), preferences.ResetTime == ResetTime.Remaining || gauge.Reset is null ? null : look.Write(gauge.Reset, TextSize.Detail, look.Label))
            : look.Write(gauge.ResetOrReason, TextSize.Detail, look.Label));

    /// <summary>초기화권, 한도를 넘긴 뒤 돈을 내고 쓰는 양, 남은 크레딧</summary>
    private FrameworkElement Extra(Extra extra) => Layout.Columns(
        8, (null, Row(4, look.Write(extra.Title, TextSize.Detail, weight: FontWeights.Medium), extra.Detail is { } detail ? look.Write(detail, TextSize.Metadata, look.Label) : null)),
        (0, look.Write(extra.Value, TextSize.Body, weight: FontWeights.Bold))).With(line => line.Height = 21);

    // 계정마다 한 줄

    private IReadOnlyList<ScreenItem> Columns => [.. new[] { ScreenItem.FiveHour, ScreenItem.Weekly }.Where(preferences.PopoverItems.Contains)];

    /// <summary>같은 이메일에 조직만 다른 계정이 있어, 가장 긴 이름이 잘리지 않는 너비로 맞춘다.</summary>
    private double NameWidth => nameWidth ??= WidestName;
    private double? nameWidth;

    private double WidestName => !ShowsNames && rows.All(row => row.TableNote is null) ? 0 : Math.Clamp(rows.Max(row =>
    {
        var name = look.Write(row.Account.Name, TextSize.Body, weight: FontWeights.SemiBold);
        name.Measure(new Windows.Foundation.Size(double.PositiveInfinity, double.PositiveInfinity));
        return name.DesiredSize.Width + 34;
    }), 136, 270);

    /// <summary>표의 첫 칸. 이름도 알릴 것도 없으면 칸을 두지 않는다.</summary>
    private IEnumerable<(double?, UIElement?)> Named(UIElement? cell) => NameWidth > 0 ? [(NameWidth, cell)] : [];

    private IEnumerable<UIElement> Table()
    {
        var titles = Columns.Select(column => ((double?)CellWidth, (UIElement?)look.Write(column == ScreenItem.FiveHour ? Say("5시간", "5-hour") : Say("주간", "Weekly"), TextSize.Metadata, look.Label)));
        var lines = rows.SelectMany((row, index) => new UIElement?[]
        {
            index > 0 && rows[index - 1].Account.Service != row.Account.Service ? Divider(4) : null, Line(row),
        });
        var header = Layout.Columns(0, [.. Named(ShowsNames ? look.Write(Say("계정", "Account"), TextSize.Metadata, look.Label) : null), .. titles]);
        return [header.With(row => row.Margin = new Thickness(6, 0, 0, 4)), Scrolling(Column(0, lines), services)];
    }

    private Button Line(AccountRow row)
    {
        var name = Column(0, ShowsNames ? look.Write(row.Account.Name, TextSize.Body, weight: row.IsInMenuBar ? FontWeights.SemiBold : FontWeights.Normal) : null,
            row.TableNote is { } note ? look.Write(note, TextSize.Metadata, look.Label) : null).With(cell => cell.VerticalAlignment = VerticalAlignment.Center);
        var cells = Columns.Select(column => ((double?)CellWidth, (UIElement?)Cell(column == ScreenItem.FiveHour ? row.FiveHour : row.Weekly)));
        var titled = Named(Layout.Columns(8, (0, ShowsLogos ? look.Logo(row.Account.Service) : null), (null, name)).With(cell => cell.Margin = new Thickness(0, 0, 8, 0)));
        return look.Flat(Layout.Columns(0, [.. titled, .. cells]), new Thickness(6, 0, 6, 0), Corner.Button, row.IsInMenuBar ? look.Selected : null).With(button =>
        {
            (button.HorizontalAlignment, button.HorizontalContentAlignment, button.Height) = (HorizontalAlignment.Stretch, HorizontalAlignment.Left, 42);
            Selects(button, row, row.TableSpoken);
        });
    }

    private UIElement Cell(Gauge? gauge) => gauge is null
        ? look.Write("-", TextSize.Body, look.Faint)
        : Column(0, Row(5, look.Percent(gauge).With(text => text.Width = 38), look.Meter(gauge, 34)), look.Write(gauge.ResetOrReason, TextSize.Metadata, look.Label))
            .With(cell => cell.VerticalAlignment = VerticalAlignment.Center);
}
