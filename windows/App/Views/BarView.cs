using Microsoft.UI;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Documents;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using static AgentUsage.Layout;

namespace AgentUsage;

/// <summary>작업 표시줄에 자리가 모자랄 때 남길 것. 뒤로 갈수록 짧다.</summary>
internal enum BarDetail
{
    All,
    NoResets,
    /// <summary>그림만. 배터리는 숫자가 그림 안에 있고, 숫자 모양은 그림이 없어 숫자가 남는다.</summary>
    Picture,
}

/// <summary>
/// 작업 표시줄에 보일 것. 서비스마다 고른 계정의 값과, 켜 두었으면 나머지 계정의 작은 막대를 그린다.
/// 글자의 크기와 두 줄의 높이는 옆에 있는 시계와 맞춘다.
/// </summary>
internal sealed class BarView(IReadOnlyList<AccountRow> rows, AppPreferences preferences, Look look)
{
    /// <summary>두 줄 글자와 나란히 놓는 그림의 높이</summary>
    private const double Tall = 30;

    /// <summary>화면을 보지 않고도 알 수 있게 읽어 주는 글</summary>
    internal static string Spoken(IReadOnlyList<AccountRow> rows)
    {
        var shown = rows.Where(row => row.IsInMenuBar).Select(row => row.Bar.Spoken).ToList();
        return shown.Count == 0 ? Say("연결된 계정 없음", "No connected accounts") : string.Join(". ", shown);
    }

    /// <summary>주어진 폭에 들어가는 가장 자세한 모습</summary>
    internal FirstFitting Make() => new FirstFitting { RequestedTheme = look.Theme }.With(stages =>
    {
        Center(stages);
        foreach (var detail in Enum.GetValues<BarDetail>()) stages.Children.Add(Accounts(detail));
    });

    internal StackPanel Accounts(BarDetail detail) => Row(12, rows.Where(row => row.IsInMenuBar).Select(row => Account(row, detail))).With(Center);

    private StackPanel Account(AccountRow row, BarDetail detail)
    {
        var bar = row.Bar;
        var logo = preferences.ShowsServiceIconsInBar ? look.Logo(row.Account.Service) : null;
        UIElement? picture = preferences.BarShape switch
        {
            BarShape.Ring => Rings(bar, logo),
            BarShape.Bar when bar.Gauges.Count > 0 => Row(2, bar.Gauges.Select(gauge => Upright(gauge, look.LevelFill(gauge.Level)).With(one =>
            {
                // 0%면 채운 곳이 없어 테두리로 알린다.
                if (bar.IsBlocked) one.Children.Add(Outline(one.CornerRadius));
            }))).With(Center),
            _ => null,
        };
        var others = rows.Where(other => preferences.ShowsOtherAccountsInBar && !other.IsInMenuBar && other.Account.Service == row.Account.Service)
            .Select(other => Other(other.Bar)).ToList();
        return Row(
            5, preferences.BarShape == BarShape.Ring ? null : logo, picture,
            picture is null || detail != BarDetail.Picture ? Lines(bar, preferences.ShowsResetInBar && detail == BarDetail.All) : null,
            bar.Credits is { } credits && detail != BarDetail.Picture ? Text(credits.Text, 12, credits.ExpiresSoon ? look.Warning : look.Label).With(Center) : null,
            row.StaleReason is null ? null : new FontIcon { Glyph = "\uE7BA", FontSize = 11, Foreground = look.Warning },
            others.Count == 0 ? null : Row(2, others).With(Center));
    }

    /// <summary>한도가 하나면 아랫줄이 초기화 시각이고, 둘이면 줄마다 한도 하나와 그 시각이다.</summary>
    private Grid Lines(Bar bar, bool showsReset)
    {
        var isBattery = preferences.BarShape == BarShape.Battery;
        var lines = new Grid { ColumnSpacing = 5, RowSpacing = isBattery ? 2 : 0, ColumnDefinitions = { new() { Width = GridLength.Auto }, new() { Width = GridLength.Auto } } };
        Center(lines);
        void Add(FrameworkElement child, int line, int column = 0)
        {
            while (lines.RowDefinitions.Count <= line) lines.RowDefinitions.Add(new() { Height = GridLength.Auto });
            Grid.SetRow(child, line);
            Grid.SetColumn(child, column);
            lines.Children.Add(child);
        }
        if (bar.Gauges.Count == 0) Add(look.Write("-", TextSize.Detail), 0);
        var isAlone = bar.Gauges.Count < 2;
        foreach (var (line, gauge) in bar.Gauges.Index())
        {
            Add(isBattery ? Battery(gauge, bar.IsBlocked) : Text(gauge.Percent, 12, bar.IsBlocked ? look.Blocked : look.Number(gauge.Level), FontWeights.SemiBold), line);
            if (!isAlone && showsReset && gauge.Reset is { } reset) Add(Text(reset, 11, look.Label), line, 1);
        }
        if (isAlone && showsReset && bar.Reset is { } next)
            Add(Text(next, 11, look.Label).With(text => text.HorizontalAlignment = isBattery ? HorizontalAlignment.Center : HorizontalAlignment.Left), 1);
        // 아랫줄이 있어도 한 칸만 쓰면 둘째 칸의 간격이 남지 않게 한다.
        if (isAlone || !showsReset) lines.ColumnSpacing = 0;
        return lines;
    }

    private static void Center(FrameworkElement element) => element.VerticalAlignment = VerticalAlignment.Center;

    /// <summary>값이 바뀌어도 폭이 흔들리지 않게 숫자의 너비를 같게 한다.</summary>
    private TextBlock Text(string text, double size, Brush brush, Windows.UI.Text.FontWeight? weight = null) => look.Write(text, size, brush, weight).With(Tabular);

    private static void Tabular(TextBlock text) => Typography.SetNumeralAlignment(text, FontNumeralAlignment.Tabular);

    /// <summary>숫자가 채운 곳과 빈 곳에 걸쳐도 한 색으로 읽히게 어두운 작업 표시줄에서는 빈 곳을 밝게 한다.</summary>
    private Grid Battery(Gauge gauge, bool isBlocked)
    {
        const double width = 26;
        var corner = Corner.Chip;
        var box = new Grid { Width = width, Height = 14, CornerRadius = corner, Background = look.Fill(look.IsDark ? 0.5 : 0.24), HorizontalAlignment = HorizontalAlignment.Center };
        box.Children.Add(new Rectangle
        {
            Width = width * (gauge.Fill ?? 0), Fill = look.LevelFill(gauge.Level == Level.Exhausted ? Level.Unknown : gauge.Level), HorizontalAlignment = HorizontalAlignment.Left,
        });
        box.Children.Add(new TextBlock
        {
            Text = gauge.Number, FontSize = 10.5, FontWeight = FontWeights.Bold, Foreground = new SolidColorBrush(Colors.Black) { Opacity = 0.88 },
            HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, -1, 0, 0),
        }.With(Tabular));
        if (isBlocked) box.Children.Add(Outline(corner));
        return box;
    }

    private Border Outline(CornerRadius corner) => new() { BorderBrush = look.Blocked, BorderThickness = new Thickness(1), CornerRadius = corner };

    /// <summary>서비스 아이콘을 감싼다. 한도가 둘이면 바깥이 5시간, 안이 주간이다.</summary>
    private Grid Rings(Bar bar, Image? logo)
    {
        const double step = 7;
        var rings = new Grid { Width = Tall, Height = Tall };
        Center(rings);
        if (bar.Gauges.Count == 0) rings.Children.Add(look.Ring(Tall, 0, look.Label));
        foreach (var (index, gauge) in bar.Gauges.Index())
            rings.Children.Add(look.Ring(Tall - step * index, bar.IsBlocked ? 1 : gauge.Fill ?? 0, bar.IsBlocked ? look.Blocked : look.LevelFill(gauge.Level)));
        if (logo is null) return rings;
        logo.HorizontalAlignment = HorizontalAlignment.Center;
        if (bar.Gauges.Count > 1) (logo.Width, logo.Height) = (12, 12);
        rings.Children.Add(logo);
        return rings;
    }

    /// <summary>다른 계정이 남았는지만 보인다. 순서는 팝오버와 같다.</summary>
    private Grid Other(Bar account) => account.IsBlocked
        ? Upright(null, look.Label).With(bar => bar.Children.Add(Outline(bar.CornerRadius)))
        : Upright(account.Tightest, look.LevelFill(account.Tightest?.Level ?? Level.Unknown));

    private Grid Upright(Gauge? gauge, Brush brush)
    {
        const double width = 3.5, round = width / 2;
        var bar = new Grid { Width = width, Height = Tall, CornerRadius = new CornerRadius(round), Background = look.Fill(0.2) };
        if (gauge?.Fill is > 0 and var fill)
            bar.Children.Add(new Rectangle { Height = Math.Max(width, Tall * fill), Fill = brush, RadiusX = round, RadiusY = round, VerticalAlignment = VerticalAlignment.Bottom });
        return bar;
    }
}
