using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using static AgentUsage.Layout;

namespace AgentUsage;

/// <summary>윈도우가 가진 앱의 상태. 여기서는 보이고 바꾸기만 한다.</summary>
internal sealed record SystemState(
    bool OpensAtLogin, Action<bool> SetOpensAtLogin, string? StartupNote, bool AreAlertsDenied, string Version, Action Reset, Action? CheckForUpdates = null,
    string? DetailedLog = null, Action<bool>? SetDetailedLog = null, Action? SaveLog = null);

/// <summary>표시 방식과 알림. 고른 것은 바로 저장하고, 미리보기만 다시 그린다.</summary>
internal sealed class PreferencesView
{
    private const string ReleaseNotes = "https://github.com/ChoSeongmin1128/agent-usage/releases";
    private readonly PreferenceStore store;
    private readonly Look barLook;
    private readonly Border preview = new() { HorizontalAlignment = HorizontalAlignment.Center, Height = 48, Padding = new Thickness(12, 0, 12, 0), CornerRadius = Corner.Chip };
    private readonly List<(PopoverPreset Preset, Button Tile)> tiles = [];
    private readonly Look look;
    private readonly SettingsParts parts;
    private SettingsParts alertParts;
    private Measure alertMeasure;
    /// <summary>보이는 값을 바꾸면 알림을 고르는 단추의 글도 바뀐다.</summary>
    private readonly Border alertLine = new();
    private readonly Border log = new();

    internal PreferencesView(PreferenceStore store, Look look, Look barLook, SystemState system)
    {
        (this.store, this.look, this.barLook) = (store, look, barLook);
        preview.Background = barLook.Surface;
        (parts, alertParts) = (new(look), new(look));
        AppPreferences Now() => store.Current;
        WriteAlertLine();
        Root = Column(
            18,
            parts.Section(
                Say("작업 표시줄", "Taskbar"), preview,
                parts.Line(Say("작업 표시줄에 보이기", "Show in taskbar"), parts.Switch(() => Now().ShowsBar, isOn => Change(now => now with { ShowsBar = isOn })), Say("끄면 트레이 아이콘만 남습니다.", "When off, only the tray icon stays.")),
                parts.Line(Say("모양", "Style"), parts.Choice([(BarShape.Ring, Say("링", "Ring")), (BarShape.Battery, Say("배터리", "Battery")), (BarShape.Bar, Say("막대", "Bar")), (BarShape.Number, Say("숫자", "Number"))], () => Now().BarShape, shape => Change(now => now with { BarShape = shape }))),
                parts.Line(Say("한도", "Limits"), parts.Choice([(BarLimits.FiveHour, Say("5시간", "5-hour")), (BarLimits.Weekly, Say("주간", "Weekly")), (BarLimits.Both, Say("둘 다", "Both"))], () => Now().BarLimits, limits => Change(now => now with { BarLimits = limits }))),
                parts.Line(Say("서비스 아이콘 보이기", "Show service icons"), parts.Switch(() => Now().ShowsServiceIconsInBar, isOn => Change(now => now with { ShowsServiceIconsInBar = isOn }))),
                parts.Line(Say("초기화 시각 보이기", "Show reset time"), parts.Switch(() => Now().ShowsResetInBar, isOn => Change(now => now with { ShowsResetInBar = isOn }))),
                parts.Line(Say("초기화권 수 보이기", "Show reset credits"), parts.Switch(() => Now().ShowsResetCreditsInBar, isOn => Change(now => now with { ShowsResetCreditsInBar = isOn }))),
                parts.Line(Say("다른 계정을 작은 막대로 보이기", "Show other accounts as small bars"), parts.Switch(() => Now().ShowsOtherAccountsInBar, isOn => Change(now => now with { ShowsOtherAccountsInBar = isOn })))),
            parts.Section(
                Say("팝오버", "Popover"), Tiles(),
                parts.Line(Say("보이는 항목", "Show"), parts.Choices([(ScreenItem.FiveHour, Say("5시간", "5-hour")), (ScreenItem.Weekly, Say("주간", "Weekly")), (ScreenItem.Models, Say("모델별", "Per model")), (ScreenItem.ResetCredits, Say("초기화권", "Reset credits"))], () => Now().PopoverItems, items => Change(now => now with { PopoverItems = items }))),
                parts.Line(Say("떼어 낸 창의 불투명도", "Detached window opacity"), parts.Opacity(() => Now().DetachedOpacity, value => Change(now => now with { DetachedOpacity = value })), Say("팝오버를 끌거나 떼어 내기를 누르면 그 위치에 늘 떠 있습니다.", "Drag the popover or click Detach to keep it on screen."))),
            parts.Section(
                Say("표시 형식", "Format"),
                parts.Line(Say("보이는 값", "Value"), parts.Choice([(Measure.Remaining, Say("남은 양", "Remaining")), (Measure.Used, Say("사용한 양", "Used"))], () => Now().Measure, measure => Change(now => now with { Measure = measure }))),
                parts.Line(Say("초기화 시각", "Reset time"), parts.Choice([(ResetTime.Hour24, "21:21"), (ResetTime.Hour12, Say("오후 9:21", "9:21 PM")), (ResetTime.Remaining, "2h 40m")], () => Now().ResetTime, time => Change(now => now with { ResetTime = time })))),
            parts.Section(
                Say("알림", "Alerts"),
                alertLine,
                parts.Line(Say("초기화되면 알림", "When a limit resets"), parts.Switch(() => Now().AlertsOnReset, isOn => Change(now => now with { AlertsOnReset = isOn }))),
                parts.Line(Say("알릴 서비스", "Services"), parts.Choices([.. Enum.GetValues<Service>().Select(service => (service, service.DisplayName()))], () => Now().AlertServices, services => Change(now => now with { AlertServices = services }))),
                parts.Line(Say("알릴 한도", "Limits"), parts.Choices([(ScreenItem.FiveHour, Say("5시간", "5-hour")), (ScreenItem.Weekly, Say("주간", "Weekly")), (ScreenItem.Models, Say("모델별", "Per model"))], () => Now().AlertItems, items => Change(now => now with { AlertItems = items }))),
                system.AreAlertsDenied ? parts.Line(Say("Windows가 이 앱의 알림을 막고 있습니다.", "Windows is blocking this app's notifications."), Link("ms-settings:notifications", Say("Windows 설정 열기", "Open Windows Settings"))) : null),
            parts.Section(
                Say("앱", "App"),
                parts.Line(Say("Windows에 로그인하면 자동 시작", "Open when you sign in to Windows"), SettingsParts.Switch(system.OpensAtLogin, system.SetOpensAtLogin)),
                system.StartupNote is { } blocked ? parts.Line(blocked, Link("ms-settings:startupapps", Say("Windows 설정 열기", "Open Windows Settings"))) : null,
                parts.Line(Say($"버전 {system.Version}", $"Version {system.Version}"), Row(
                    8, Link(ReleaseNotes, Say("바뀐 점", "What's New")),
                    system.CheckForUpdates is { } check ? new Button { Content = Say("업데이트 확인", "Check for Updates") }.With(button => button.Click += (_, _) => check()) : null)),
                parts.Line(Say("설정과 연결한 로그인", "Settings and logins"), new Button { Content = Say("모두 지우기", "Erase All") }.With(button => button.Click += (_, _) => system.Reset()))),
            log);
        // 문제를 찾을 때만 쓰므로 Alt를 눌러야 나온다. 켜져 있으면 늘 보인다.
        log.Child = parts.Section(
            Say("로그", "Log"),
            parts.Line(Say("최근 로그", "Recent log"), new Button { Content = Say("파일로 저장", "Save to File") }.With(button => button.Click += (_, _) => system.SaveLog?.Invoke())),
            parts.Line(
                Say("자세한 로그", "Detailed log"), SettingsParts.Switch(system.DetailedLog is not null, isOn => system.SetDetailedLog?.Invoke(isOn)),
                system.DetailedLog is { } left ? Say($"{left} 뒤 자동으로 꺼짐", $"Turns off in {left}") : Say("켜면 2시간 뒤 자동으로 꺼짐", "Turns off after 2 hours")));
        log.Visibility = system.DetailedLog is null ? Visibility.Collapsed : Visibility.Visible;
        Mark();
    }

    internal FrameworkElement Root { get; }

    internal void ShowLog() => log.Visibility = Visibility.Visible;

    /// <summary>계정의 값이나 표시 방식이 바뀌면 미리보기를 맞춘다.</summary>
    internal void Update(IReadOnlyList<AccountRow> rows)
    {
        preview.Child = new BarView(rows, store.Current, barLook).Make();
        // 명령이나 떼어 낸 창에서도 바꿀 수 있다.
        parts.Refresh();
        if (store.Current.Measure != alertMeasure) WriteAlertLine(); else alertParts.Refresh();
        Mark();
    }

    private void Change(Func<AppPreferences, AppPreferences> change) => store.Change(change);

    private void WriteAlertLine()
    {
        alertMeasure = store.Current.Measure;
        alertParts = new(look);
        var isRemaining = alertMeasure == Measure.Remaining;
        var choices = alertParts.Choices(
            [.. new[] { 50, 20, 10, 5 }.Select(left => (left, $"{(isRemaining ? left : 100 - left)}%"))], () => store.Current.AlertsAtRemaining,
            at => Change(now => now with { AlertsAtRemaining = at }));
        alertLine.Child = alertParts.Line(isRemaining ? Say("남은 양이 줄면 알림", "When remaining falls to") : Say("사용한 양이 늘면 알림", "When usage reaches"), choices);
    }

    private static HyperlinkButton Link(string page, string title) => new() { Content = title, NavigateUri = new Uri(page) };

    // 프리셋 모양을 줄여 그린 단추

    private StackPanel Tiles()
    {
        foreach (var (preset, title) in new[] { (PopoverPreset.Compact, Say("간소화", "Compact")), (PopoverPreset.Regular, Say("일반", "Regular")), (PopoverPreset.Continuous, Say("이어 보기", "Continuous")), (PopoverPreset.Table, Say("한 표", "Table")), (PopoverPreset.Ring, Say("링", "Ring")), (PopoverPreset.Strip, Say("한 줄 띠", "Strip")) })
        {
            var sketch = new Border { Child = Sketch(preset), Height = 52, Padding = new Thickness(8), CornerRadius = Corner.Chip, Background = look.Surface };
            var tile = new Button
            {
                Content = Column(6, sketch, look.Write(title, TextSize.Detail).With(text => text.HorizontalAlignment = HorizontalAlignment.Center)),
                HorizontalAlignment = HorizontalAlignment.Stretch, HorizontalContentAlignment = HorizontalAlignment.Stretch, Padding = new Thickness(8), Tag = title,
            };
            tile.Click += (_, _) => Change(now => now with { PopoverPreset = preset });
            tiles.Add((preset, tile));
        }
        return Column(8, tiles.Chunk(3).Select(line => Layout.Columns(8, line.Select(tile => ((double?)null, (UIElement?)tile.Tile))))).With(all => all.Margin = new Thickness(0, 6, 0, 6));
    }

    private void Mark()
    {
        foreach (var (preset, tile) in tiles)
        {
            var isSelected = store.Current.PopoverPreset == preset;
            tile.BorderBrush = isSelected ? look.LevelFill(Level.Plenty) : look.Clear;
            tile.BorderThickness = new Thickness(1.5);
            tile.Background = isSelected ? look.Selected : look.Hover;
            AutomationProperties.SetName(tile, isSelected ? Say($"{tile.Tag}, 선택됨", $"{tile.Tag}, selected") : (string)tile.Tag);
        }
    }

    private StackPanel Sketch(PopoverPreset preset)
    {
        Rectangle Bar(double width, double height = 2.5) => new()
        {
            Width = width, Height = height, RadiusX = height / 2, RadiusY = height / 2, Fill = look.Fill(0.4), HorizontalAlignment = HorizontalAlignment.Left,
        };
        const double full = 76;
        StackPanel Ring() => Row(4, new Ellipse { Width = 14, Height = 14, Stroke = look.Fill(0.4), StrokeThickness = 2.5 }, Column(3, Bar(16), Bar(11)).With(lines => lines.VerticalAlignment = VerticalAlignment.Center));
        return Column(3.5, preset switch
        {
            PopoverPreset.Compact => [Bar(full * 0.3), Bar(full), Bar(full), Bar(full * 0.3), Bar(full), Bar(full)],
            PopoverPreset.Regular => [Bar(full * 0.3), Bar(full, 5), Bar(full * 0.5), Bar(full, 5), Bar(full * 0.5)],
            PopoverPreset.Continuous => Enumerable.Range(0, 6).Select(_ => Bar(full)),
            PopoverPreset.Ring => Enumerable.Range(0, 2).Select(_ => Row(8, Ring(), Ring())),
            PopoverPreset.Strip => [Row(4, Bar(16), Bar(16), Bar(16), Bar(16))],
            _ => Enumerable.Range(0, 6).Select(_ => Row(4, Bar(22), Bar(22), Bar(22))),
        }).With(all => (all.Width, all.VerticalAlignment) = (full, VerticalAlignment.Center));
    }
}
