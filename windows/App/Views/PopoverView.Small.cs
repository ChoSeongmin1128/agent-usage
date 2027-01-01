using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using static AgentUsage.Layout;

namespace AgentUsage;

/// <summary>작업 표시줄의 그림을 닮은 두 모양. 링은 시각까지 보이고, 한 줄 띠는 늘 띄워 두기에 가장 작다.</summary>
internal sealed partial class PopoverView
{
    /// <summary>계정 하나의 양옆 여백. 마우스를 올리면 여기까지 바탕이 칠해진다.</summary>
    private const double CellSide = 6;
    private const double StripSide = 4, StripGap = 2;

    private bool IsRing => preferences.PopoverPreset == PopoverPreset.Ring && rows.Count > 0;
    private bool IsStrip => preferences.PopoverPreset == PopoverPreset.Strip && rows.Count > 0;

    /// <summary>계정 말고 함께 보일 것이 들어가는 너비</summary>
    private double Least => HasConnections || content.OpensAtLogin is not null ? 330 : services.Any(content.Issues.ContainsKey) ? 212 : IsRing && !IsBare ? 130 : 0;

    // 링

    private double RingWidth => rows.Count > 1 ? 340 : 2 * 6 + Widest(0, 340, rows.Select(Ring)) + 2 * CellSide;

    /// <summary>계정이 여럿이면 두 줄로 나란히 놓는다.</summary>
    private StackPanel Rings() => Column(2, rows.Select(row => Pressed(Ring(row), row, 4)).Chunk(2).Select(pair =>
        rows.Count == 1 ? (UIElement)pair[0] : Layout.Columns(2, (null, pair[0]), (null, pair.ElementAtOrDefault(1)))));

    private Button Pressed(FrameworkElement view, AccountRow row, double above) => look.Flat(view, new Thickness(CellSide, above, CellSide, above), Corner.Button).With(button =>
    {
        (button.HorizontalAlignment, button.HorizontalContentAlignment) = (HorizontalAlignment.Stretch, HorizontalAlignment.Stretch);
        Selects(button, row, row.TableSpoken);
    });

    private Grid Ring(AccountRow row)
    {
        var note = (Columns.Count == 0 ? row.TableNote : row.BriefNote) is { } text ? look.Write(text, TextSize.Metadata, look.Label) : null;
        var lines = Column(0, Columns.Select(column => Value(row, column)).Select(gauge => gauge is null
            ? look.Write("-", TextSize.Metadata, look.Label).With(none => none.Height = 15)
            : (UIElement)Layout.Columns(5, (0, look.Percent(gauge, 12.5)), (null, look.Write(gauge.ResetOrReason, TextSize.Metadata, look.Label))).With(line => line.Height = 15)));
        lines.VerticalAlignment = VerticalAlignment.Center;
        if (!ShowsNames) return Layout.Columns(8, (0, Picture(row)), (0, lines), (null, note));
        // 이름의 바탕이 아니라 글자를 숫자와 맞춘다.
        if (Columns.Count > 0)
        {
            if (note is not null) note.MaxWidth = 60;
        }
        else if (note is not null)
        {
            // 숫자가 없으니 그 자리에 쓴다.
            lines.Children.Add(note);
            note = null;
        }
        var name = Layout.Pair(3, NameChip(row), note).With(pair => pair.Margin = new Thickness(-ChipPadding.Left, 0, 0, 1));
        return Layout.Columns(8, (0, Picture(row)), (null, Column(0, name, lines).With(all => all.VerticalAlignment = VerticalAlignment.Center)));
    }

    /// <summary>바깥이 5시간, 안이 주간이다. 하나라도 다 쓰면 작업 표시줄처럼 모두 빨갛다.</summary>
    private Grid Picture(AccountRow row)
    {
        const double size = 40, width = 3;
        var picture = new Grid { Width = size, Height = size, VerticalAlignment = VerticalAlignment.Center };
        var gauges = Columns.Select(column => Value(row, column)).DefaultIfEmpty(null);
        foreach (var (gauge, radius) in gauges.Zip([18, 13.2]))
        {
            picture.Children.Add(row.Bar.IsBlocked
                ? look.Ring(2 * radius + width, 1, look.Blocked, width, 0.13)
                : look.Ring(2 * radius + width, gauge?.Fill ?? 0, look.LevelFill(gauge?.Level ?? Level.Unknown), width, 0.13));
            if (gauge?.Pace is { } pace) picture.Children.Add(look.PaceOnRing(size, radius, pace));
        }
        picture.Children.Add(look.Logo(row.Account.Service, 14).With(logo => (logo.Width, logo.Height, logo.HorizontalAlignment) = (13, 13, HorizontalAlignment.Center)));
        return picture;
    }

    // 한 줄 띠

    /// <summary>띄워 둔 창에 계정이 하나면 버튼을 겹칠 자리가 없어, 마우스를 올릴 때만 옆에 나온다.</summary>
    private FrameworkElement? stripTools;

    private IReadOnlyList<double> StripCells => stripCells ??= [.. rows.Select(row => Widest(0, 248, [Short(row)]) + 2 * CellSide)];
    private IReadOnlyList<double>? stripCells;

    /// <summary>구분선, 그 양옆의 여백, 버튼</summary>
    private double StripToolsWidth => 13 + (IsBare ? 4 * 25 + 3 * 2 : 3 * 25 + 2 * 2);

    private double StripWidth(bool hasTools)
    {
        var (columns, widest) = StripColumns;
        var cells = columns == rows.Count ? StripCells.Sum() : columns * widest;
        return 2 * StripSide + cells + (columns - 1) * StripGap + (hasTools ? StripToolsWidth : 0);
    }

    /// <summary>한 줄에 놓을 계정 수. 화면보다 넓어지면 칸을 맞춰 여러 줄로 놓는다.</summary>
    private (int Columns, double Widest) StripColumns
    {
        get
        {
            var (room, widest) = (maximumWidth - 2 * StripSide - StripToolsWidth, StripCells.Max());
            if (StripCells.Sum() + (rows.Count - 1) * StripGap <= room) return (rows.Count, widest);
            return (Math.Clamp((int)((room + StripGap) / (widest + StripGap)), 1, Math.Max(1, rows.Count - 1)), widest);
        }
    }

    private Grid Strip()
    {
        var (columns, widest) = StripColumns;
        var isWrapped = columns < rows.Count;
        var lines = Column(0, rows.Select((row, index) => Pressed(Short(row), row, 4).With(button => button.Width = isWrapped ? widest : StripCells[index]))
            .Chunk(columns).Select(line => Row(StripGap, line)));
        var tools = IsBare && rows.Count > 1 ? null : Row(6, new Border { Width = 1, Height = 20, Background = look.Line, VerticalAlignment = VerticalAlignment.Center }, Toolbar())
            .With(tools => (tools.Margin, tools.VerticalAlignment) = (new Thickness(6, 0, 0, 0), VerticalAlignment.Center));
        if (IsBare) stripTools = tools;
        return Layout.Columns(0, (null, lines), (0, tools));
    }

    /// <summary>왼쪽이 5시간, 오른쪽이 주간이다. 이름은 같은 서비스의 계정이 둘 이상일 때만 보인다.</summary>
    private StackPanel Short(AccountRow row)
    {
        var isNamed = ShowsNames && (Columns.Count == 0 || rows.Count(other => other.Account.Service == row.Account.Service) > 1 || rows.Count == 1);
        var name = isNamed ? NameChip(row).With(chip => (chip.Padding, chip.MaxWidth) = (new Thickness(4, 1, 4, 2), 110)) : null;
        return Row(
            5, [
                services.Count > 1 ? look.Logo(row.Account.Service, 14) : null, name,
                .. Columns.Select(column => Value(row, column)).Select(gauge => Column(0, Number(gauge), look.Meter(gauge, 36, 3, 1.5))),
                Columns.Count == 0 && row.TableNote is { } note ? look.Write(note, TextSize.Metadata, look.Label) : null,
                row.StaleReason is null ? null : new FontIcon { Glyph = "\uE7BA", FontSize = 11, Foreground = look.Warning },
            ]).With(all => all.VerticalAlignment = VerticalAlignment.Center);
    }

    private TextBlock Number(Gauge? gauge) => (gauge is null ? look.Write("-", TextSize.Detail, look.Label) : look.Percent(gauge, TextSize.Detail))
        .With(text => (text.LineHeight, text.LineStackingStrategy) = (14, LineStackingStrategy.BlockLineHeight));
}
