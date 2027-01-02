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
/// <param name="maximumWidth">한 줄 띠가 화면보다 넓어지면 줄을 바꾼다.</param>
internal sealed partial class PopoverView(PopoverContent content, Look look, PopoverActions actions, double maximumListHeight, double maximumWidth = double.PositiveInfinity)
{
    /// <summary>한 표의 칸 사이, 줄의 양옆, 창의 양옆</summary>
    private const double CellGap = 12, RowSide = 6, TableSide = 8;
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
    private bool ShowsNames => !(IsBare || IsSmall) || content.Rows.Count > 1 || rows is [{ Gauges.Count: 0, Extras.Count: 0, Note: null }];
    private bool ShowsLogos => ShowsNames && (!IsBare || content.Rows.Select(row => row.Account.Service).Distinct().Count() > 1);
    /// <summary>계정마다 한 줄인 가장 작은 모양</summary>
    private bool IsTable => preferences.PopoverPreset == PopoverPreset.Table && rows.Count > 0;
    /// <summary>모든 계정을 작게 모아 보이는 모양. 들어가지 않는 것은 마우스를 올리면 나온다.</summary>
    private bool IsSmall => IsTable || IsRing || IsStrip;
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
            panel.Margin = IsRing ? new Thickness(6) : IsStrip ? new Thickness(StripSide, IsBare ? 2 : 3, StripSide, IsBare ? 2 : 3)
                : !IsTable ? new Thickness(12) : IsBare ? new Thickness(TableSide) : new Thickness(TableSide, 10, TableSide, 6);
            panel.Width = Width - panel.Margin.Left - panel.Margin.Right;
            panel.RequestedTheme = look.Theme;
        });
        if (!IsBare) return IsStrip ? view : Column(0, view, Footer()).With(all => all.RequestedTheme = look.Theme);
        if (stripTools is { } hidden)
        {
            // 겹쳐 놓으면 숫자가 가리므로 창을 넓혀 옆에 보인다.
            var narrow = view.Width;
            tools = new HoverTools(view, isShown => (hidden.Visibility, view.Width) = isShown ? (Visibility.Visible, Math.Max(narrow, StripWidth(hasTools: true) - 2 * StripSide)) : (Visibility.Collapsed, narrow));
            return view;
        }
        var overlay = HoverTools.Overlay(look, HasTabs && services.Count > 1 ? Tabs() : null, Toolbar());
        overlay.Margin = IsStrip ? new Thickness(3, 2, 3, 0) : new Thickness(6, 4, 6, 0);
        // 없애지 않고 비치게만 해야 키보드로 옮겨 올 수 있다.
        tools = new HoverTools(overlay, isShown => (overlay.Opacity, overlay.IsHitTestVisible) = (isShown ? 1 : 0, isShown));
        var layers = new Grid { RequestedTheme = look.Theme };
        layers.Children.Add(view);
        layers.Children.Add(overlay);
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
            PopoverPreset.Ring => [.. Notices(services), Scrolling(Rings(), services)],
            PopoverPreset.Strip => [.. Notices(services), Scrolling(Strip(), services)],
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
        PopoverPreset.Table when rows.Count > 0 => Math.Max(HasConnections || content.OpensAtLogin is not null ? 330 : IsBare ? 140 : 212, TableWidth),
        PopoverPreset.Ring when rows.Count > 0 => Math.Max(Least, RingWidth),
        PopoverPreset.Strip when rows.Count > 0 => Math.Max(Least, StripWidth(hasTools: !IsBare)),
        // 연결할 것의 단추 두 개가 들어가는 너비
        _ => HasConnections || content.OpensAtLogin is not null ? 330 : 310,
    };

    // 버튼 줄

    /// <summary>창의 맨 아래. 누른 숫자 바로 위라 마우스에서 가장 가깝다.</summary>
    private Border Footer() => new()
    {
        Background = look.Footer, BorderBrush = look.Line, BorderThickness = new Thickness(0, 1, 0, 0), Padding = IsSmall ? new Thickness(12, 3, 8, 3) : new Thickness(12, 6, 8, 6),
        Child = Layout.Columns(8, (null, rows.Count == 0 || IsSmall ? null : HasTabs ? Tabs() : look.Write(Say("모든 계정", "All Accounts"), TextSize.Body, weight: FontWeights.SemiBold)), (0, Toolbar())),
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

    private IEnumerable<UIElement> Notices(IEnumerable<Service> services) => IsBare ? [] : Issues(services, IsRing ? new Thickness(6, 4, 6, 4) : IsStrip ? new Thickness(6, 5, 6, 2) : IsTable ? new Thickness(RowSide, 0, RowSide, 8) : new Thickness(0, 0, 0, 8));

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
        if (HasConnections && rows.Count > 0) yield return IsSmall ? Divider(4) : Divider(8).With(line => line.Margin = new Thickness(0, 8, 0, 0));
        foreach (var service in Services.All)
        {
            foreach (var row in stopped.Where(row => row.Account.Service == service))
            {
                // 값이 있는 계정은 쓰던 것이라 실수로 숨기지 않게 한다.
                yield return ConnectionLine.Make(
                    look, service, row.Account.ShownName, row.Status, row.Fix!.Title, () => actions.Connections.Fix(row),
                    row.NeedsConnecting ? () => actions.Connections.HideAccount(row.Account) : null, isShort: IsSmall, names: row.Account.FullNames);
            }
            if (content.Missing.Contains(service))
                yield return ConnectionLine.Make(look, service, () => actions.Connections.SignIn(service), () => actions.Connections.HideService(service), isShort: IsSmall);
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
        Content = Column(0, [limits, .. IsBare ? Issues(services ?? [], IsSmall ? new Thickness(RowSide, 6, RowSide, 0) : new Thickness(0, 8, 0, 0)) : [], .. Connections(), .. Welcome()]), MaxHeight = maximumListHeight, HorizontalScrollMode = ScrollMode.Disabled,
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
    private Button Chip(AccountRow row) => look.Flat(ChipName(row), ChipPadding, Corner.Chip, look.Fill(row.IsInMenuBar ? 0.2 : 0.06)).With(button => Selects(button, row, Spoken(row.Account)));

    private static readonly Thickness ChipPadding = new(6, 1, 6, 2);

    /// <summary>줄 전체를 누르는 모양의 이름. 작업 표시줄에 보이는 계정은 바탕으로 구별한다.</summary>
    private Border NameChip(AccountRow row) =>
        new() { Child = ChipName(row), Padding = ChipPadding, CornerRadius = Corner.Chip, Background = row.IsInMenuBar ? look.Fill(0.2) : null, VerticalAlignment = VerticalAlignment.Center };

    private TextBlock ChipName(AccountRow row) => look.Write(row.Account.ShownName, TextSize.Detail, weight: row.IsInMenuBar ? FontWeights.SemiBold : FontWeights.Medium);

    private static string Spoken(Account account) => string.Join(", ", account.FullNames);

    /// <summary>서비스 이름 다음의 계정 이름을 화면에 쓴 이름과 이메일, 조직으로 바꿔 읽는다.</summary>
    private static string TableSpoken(AccountRow row)
    {
        var start = $"{row.Account.Service.DisplayName()}, {row.Account.Name}";
        return row.TableSpoken.StartsWith(start, StringComparison.Ordinal) ? $"{row.Account.Service.DisplayName()}, {Spoken(row.Account)}{row.TableSpoken[start.Length..]}" : row.TableSpoken;
    }

    /// <summary>이름을 줄이거나 잘라도 어느 계정인지 알 수 있게 도움말에 이메일과 조직을 모두 쓴다. 키보드로 옮겨 와도 나온다.</summary>
    private void Selects(Button button, AccountRow row, string spoken)
    {
        button.Click += (_, _) => actions.Select(row.Account);
        AutomationProperties.SetName(button, row.IsInMenuBar ? spoken + Say(", 작업 표시줄에 보임", ", shown in the taskbar") : spoken);
        AutomationProperties.SetAutomationId(button, "account:" + row.Account.Id);
        ToolTipService.SetToolTip(button, $"{string.Join('\n', row.Account.FullNames)}\n{string.Concat(Hidden(row).Select(line => line + "\n"))}{(row.IsInMenuBar ? Say("작업 표시줄에 보이는 계정", "Shown in the taskbar") : Say("작업 표시줄에 이 계정을 보이기", "Show this account in the taskbar"))}");
    }

    /// <summary>작은 모양에 들어가지 않는 모델별 한도, 초기화권 기한, 크레딧. 한 줄 띠에는 초기화 시각과 상태도 없다.</summary>
    private IEnumerable<string> Hidden(AccountRow row)
    {
        if (!IsSmall) return [];
        var columns = new[] { row.FiveHour?.Id, row.Weekly?.Id };
        var limits = row.Gauges.Where(gauge => IsStrip || !columns.Contains(gauge.Id)).Select(gauge => $"{gauge.ShortTitle} {gauge.Percent}" + (gauge.ResetOrReason is { Length: > 0 } reset ? ", " + reset : ""));
        var extras = row.Extras.Select(extra => Say($"{extra.Title} {extra.Value} {extra.Detail}", $"{extra.Title}: {extra.Value} {extra.Detail}").TrimEnd());
        return [.. limits, .. extras, .. IsStrip && row.Note is { } note ? [note] : Array.Empty<string>()];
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

    private Gauge? Value(AccountRow row, ScreenItem column) => column == ScreenItem.FiveHour ? row.FiveHour : row.Weekly;

    private double TableWidth => 2 * (TableSide + RowSide) + NameWidth + Columns.Count * (CellWidth + CellGap) - (NameWidth > 0 ? 0 : CellGap);

    private double CellWidth => cellWidth ??= Math.Max(86, Widest(0, 130, Columns.SelectMany(column => rows.Select(row => Value(row, column))).OfType<Gauge>().Select(Figures)));
    private double? cellWidth;

    /// <summary>이름과 알릴 것이 들어가는 너비. 같은 이메일에 조직만 다른 계정이 있어 되도록 자르지 않는다.</summary>
    private double NameWidth => nameWidth ??= Widest(ShowsNames ? 82 : 0, 248, rows.Select(Title));
    private double? nameWidth;

    /// <summary>놓을 때의 반올림으로 1픽셀만 모자라도 글이 잘려, 잰 것보다 조금 넓게 둔다.</summary>
    private static double Widest(double least, double most, IEnumerable<FrameworkElement> elements)
    {
        var widest = elements.Select(Layout.NaturalWidth).Append(0).Max();
        return Math.Clamp(widest > 0 ? widest + 2 : 0, least, most);
    }

    /// <summary>표의 첫 칸. 이름도 알릴 것도 없으면 칸을 두지 않는다.</summary>
    private IEnumerable<(double?, UIElement?)> Named(UIElement? cell) => NameWidth > 0 ? [(null, cell)] : [];

    private IEnumerable<UIElement> Table()
    {
        var titles = Columns.Select(column => ((double?)CellWidth, (UIElement?)look.Write(column == ScreenItem.FiveHour ? Say("5시간", "5-hour") : Say("주간", "Weekly"), TextSize.Metadata, look.Label)));
        var header = Layout.Columns(CellGap, [.. Named(null), .. titles]).With(row => (row.Height, row.Margin) = (15, new Thickness(RowSide, 0, RowSide, 2)));
        return [.. Columns.Count > 0 ? [header] : Array.Empty<UIElement>(), Scrolling(Column(0, rows.Select(Line)), services)];
    }

    private Button Line(AccountRow row)
    {
        var cells = Columns.Select(column => ((double?)CellWidth, (UIElement?)Cell(Value(row, column))));
        return look.Flat(Layout.Columns(CellGap, [.. Named(Title(row)), .. cells]), new Thickness(RowSide, 0, RowSide, 0), Corner.Button).With(button =>
        {
            (button.HorizontalAlignment, button.HorizontalContentAlignment, button.Height) = (HorizontalAlignment.Stretch, HorizontalAlignment.Stretch, 30);
            Selects(button, row, TableSpoken(row));
        });
    }

    /// <summary>이름과 그 옆의 알릴 것. 둘 다 들어가지 않으면 이름을 줄인다.</summary>
    private Grid Title(AccountRow row)
    {
        var note = row.TableNote is { } text ? look.Write(text, TextSize.Metadata, look.Label).With(text => text.MaxWidth = 130) : null;
        if (!ShowsNames) return Layout.Columns(0, (null, note));
        var logo = ShowsLogos ? look.Logo(row.Account.Service, 14) : null;
        var name = NameChip(row);
        return logo is null ? Layout.Pair(4, name, note) : Layout.Columns(4, (0, logo), (null, Layout.Pair(4, name, note)));
    }

    private FrameworkElement Cell(Gauge? gauge) => gauge is null
        ? look.Write("-", TextSize.Metadata, look.Label)
        : Column(1, Figures(gauge), look.Meter(gauge, CellWidth)).With(cell => cell.VerticalAlignment = VerticalAlignment.Center);

    private Grid Figures(Gauge gauge) => Layout.Columns(
        4, (0, look.Percent(gauge)), (null, look.Write(gauge.ResetOrReason, TextSize.Metadata, look.Label).With(reset => reset.HorizontalAlignment = HorizontalAlignment.Right))).With(line => line.Height = 15);
}
