using Microsoft.UI;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using Windows.UI;
using Windows.UI.Text;

namespace AgentUsage;

/// <summary>글자 크기. 앞의 셋은 맥의 AppDesign과 같은 이름이다.</summary>
internal static class TextSize
{
    internal const double Metadata = 11, Detail = 12, Body = 13;
    /// <summary>설정과 계정 표에서 줄의 제목</summary>
    internal const double Row = 14;
}

internal static class Corner
{
    internal static readonly CornerRadius Chip = new(4), Button = new(5), Card = new(6);
}

/// <summary>설정과 계정 표에서 줄과 카드 사이의 여백</summary>
internal static class Edge
{
    internal const double Side = 14;
    internal static readonly Thickness Row = new(Side, 0, Side, 0);
}

/// <summary>화면 전체가 함께 쓰는 색과 글자. 밝기가 바뀌면 새로 만들어 다시 그린다.</summary>
internal sealed class Look(bool isDark)
{
    internal bool IsDark => isDark;
    internal ElementTheme Theme => isDark ? ElementTheme.Dark : ElementTheme.Light;

    private Color Ink(double opacity) => isDark
        ? Color.FromArgb((byte)(opacity * 255), 255, 255, 255) : Color.FromArgb((byte)(opacity * 255), 0, 0, 0);

    internal Brush Text => new SolidColorBrush(Ink(isDark ? 1 : 0.9));
    /// <summary>작은 보조 글씨. 밝은 배경에서도 읽히는 만큼만 흐리게 한다.</summary>
    internal Brush Label => new SolidColorBrush(Ink(isDark ? 0.68 : 0.64));
    internal Brush Faint => new SolidColorBrush(Ink(isDark ? 0.5 : 0.52));
    internal Brush Track => new SolidColorBrush(Ink(0.13));
    internal Brush Pace => new SolidColorBrush(Ink(0.6));
    internal Brush Line => new SolidColorBrush(Ink(0.1));
    internal Brush Fill(double opacity) => new SolidColorBrush(Ink(opacity));
    /// <summary>보이지 않지만 마우스를 받는 바탕</summary>
    internal Brush Clear => Fill(0);
    /// <summary>마우스를 올린 줄과 고르지 않은 타일</summary>
    internal Brush Hover => Fill(0.05);
    internal Brush Card => new SolidColorBrush(isDark ? Ink(0.05) : Color.FromArgb(178, 255, 255, 255));
    internal Brush Surface => new SolidColorBrush(isDark ? Color.FromArgb(255, 32, 32, 32) : Color.FromArgb(255, 249, 249, 249));
    /// <summary>창 아래의 버튼 줄. 내용보다 조금 어둡다.</summary>
    internal Brush Footer => new SolidColorBrush(Color.FromArgb(isDark ? (byte)51 : (byte)10, 0, 0, 0));
    internal Brush Warning => new SolidColorBrush(Readable(Orange));
    internal Brush Blocked => new SolidColorBrush(isDark ? Rgb(0xFF8189) : Rgb(0xB12D3B));
    internal Brush Selected => new SolidColorBrush(Color.FromArgb(isDark ? (byte)46 : (byte)36, Green.R, Green.G, Green.B));

    private static readonly Color Green = Rgb(0x34C759);
    private static readonly Color Orange = Rgb(0xFF9F0A);

    private static Color Rgb(int value) => Color.FromArgb(255, (byte)(value >> 16), (byte)(value >> 8), (byte)value);

    private Color Of(Level level) => level switch
    {
        Level.Plenty => Green,
        Level.Caution => Rgb(0xFFCC00),
        Level.Warning => Orange,
        Level.Critical or Level.Exhausted => Rgb(0xFF453A),
        _ => Ink(0.5),
    };

    /// <summary>막대와 고리를 채우는 색</summary>
    internal Brush LevelFill(Level level) => new SolidColorBrush(Of(level));
    internal Brush Number(Level level) => new SolidColorBrush(level == Level.Unknown ? Of(level) : Readable(Of(level)));

    /// <summary>밝은 배경의 작은 글씨는 원래 색으로 읽히지 않아 어둡게 섞는다.</summary>
    private Color Readable(Color color) =>
        isDark ? color : Color.FromArgb(255, (byte)(color.R / 2), (byte)(color.G / 2), (byte)(color.B / 2));

    /// <summary>App.xaml의 스타일은 화면에 붙어야 적용돼, 붙이기 전에 너비를 재려면 글꼴을 직접 넣어야 한다.</summary>
    private static readonly FontFamily Font = (FontFamily)Application.Current.Resources["ContentControlThemeFontFamily"];

    internal TextBlock Write(string text, double size = TextSize.Detail, Brush? brush = null, FontWeight? weight = null) => new()
    {
        Text = text, FontFamily = Font, FontSize = size, Foreground = brush ?? Text, FontWeight = weight ?? FontWeights.Normal,
        TextTrimming = TextTrimming.CharacterEllipsis, TextWrapping = TextWrapping.NoWrap, VerticalAlignment = VerticalAlignment.Center,
    };

    internal TextBlock Percent(Gauge gauge, double size = TextSize.Body)
    {
        var text = Write(gauge.Percent, size, Number(gauge.Level), FontWeights.Bold);
        Microsoft.UI.Xaml.Documents.Typography.SetNumeralAlignment(text, FontNumeralAlignment.Tabular);
        return text;
    }

    /// <summary>설정과 계정 표를 담는 카드</summary>
    internal Border CardOf(UIElement child) => new()
    {
        Child = child, CornerRadius = Corner.Card, BorderThickness = new Thickness(1), BorderBrush = Line, Background = Card,
    };

    /// <summary>테두리가 없는 버튼. <paramref name="background"/>를 주지 않으면 마우스를 올릴 때만 바탕이 나온다.</summary>
    internal Button Flat(object content, Thickness padding, CornerRadius corner, Brush? background = null) => new Button
    {
        Content = content, Padding = padding, MinHeight = 0, BorderThickness = new Thickness(0), CornerRadius = corner,
        Background = background ?? Clear,
    }.With(button =>
    {
        // 밝은 화면의 기본색은 창의 바탕과 같아 보이지 않는다.
        if (background is null && !isDark) (button.Resources["ButtonBackgroundPointerOver"], button.Resources["ButtonBackgroundPressed"]) = (Hover, Fill(0.08));
    });

    /// <summary>서비스 장애 한 줄</summary>
    internal Grid Issue(Service service, ServiceIssue issue, double size)
    {
        var text = Write(issue.Line(service), size, Warning);
        (text.TextWrapping, text.MaxLines) = (TextWrapping.Wrap, 2);
        return Layout.Columns(5, (0, new FontIcon { Glyph = "\uE7BA", FontSize = size, Foreground = Warning, VerticalAlignment = VerticalAlignment.Top, Margin = new Thickness(0, 2, 0, 0) }), (null, text));
    }

    internal Image Logo(Service service, int size = 16)
    {
        var image = new Image { Width = size, Height = size, Source = Logos.Of(service, isDark, size), VerticalAlignment = VerticalAlignment.Center };
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(image, service.DisplayName());
        return image;
    }

    internal Grid Ring(double size, double fill, Brush brush, double width = 2.5, double track = 0.2)
    {
        var radius = (size - width) / 2;
        var ring = new Grid { Width = size, Height = size, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
        ring.Children.Add(new Ellipse { Stroke = Fill(track), StrokeThickness = width });
        if (fill <= 0) return ring;
        // 한 바퀴를 다 돌면 시작점과 끝점이 같아 아무것도 그려지지 않는다.
        var angle = Math.Min(fill, 0.9999) * 2 * Math.PI;
        var arc = new PathFigure { StartPoint = new(size / 2, width / 2) };
        arc.Segments.Add(new ArcSegment
        {
            Point = new(size / 2 + radius * Math.Sin(angle), size / 2 - radius * Math.Cos(angle)), Size = new(radius, radius),
            IsLargeArc = fill > 0.5, SweepDirection = SweepDirection.Clockwise,
        });
        ring.Children.Add(new Microsoft.UI.Xaml.Shapes.Path
        {
            Data = new PathGeometry { Figures = { arc } }, Stroke = brush, StrokeThickness = width,
            StrokeStartLineCap = PenLineCap.Round, StrokeEndLineCap = PenLineCap.Round,
        });
        return ring;
    }

    /// <summary>서비스 아이콘을 감싼 고리. 값을 모르면 점선이다.</summary>
    internal Grid AccountRing(Service service, Gauge? gauge, double size)
    {
        var ring = gauge?.Fill is { } fill ? Ring(size, fill, LevelFill(gauge.Level)) : new Grid { Width = size, Height = size };
        if (gauge?.Fill is null) ring.Children.Add(new Ellipse { Stroke = Fill(0.35), StrokeThickness = 1.5, StrokeDashArray = [2, 2] });
        return Around(service, ring);
    }

    internal Grid BusyRing(Service service, double size)
    {
        var ring = new Grid { Width = size, Height = size };
        ring.Children.Add(new ProgressRing { IsActive = true, Width = size, Height = size, MinWidth = 0, MinHeight = 0 });
        return Around(service, ring);
    }

    private Grid Around(Service service, Grid ring)
    {
        ring.Children.Add(Logo(service, 14).With(logo => logo.HorizontalAlignment = HorizontalAlignment.Center));
        return ring;
    }

    /// <summary>고리를 가로지르는 눈금. 막대의 세로 바와 같이 한도 기간이 얼마나 지났는지를 보인다.</summary>
    /// <param name="size">눈금을 얹을 그림의 크기</param>
    internal Line PaceOnRing(double size, double radius, double pace)
    {
        var angle = pace * 2 * Math.PI;
        double X(double at) => size / 2 + at * Math.Sin(angle);
        double Y(double at) => size / 2 - at * Math.Cos(angle);
        const double reach = 2.6;
        return new() { X1 = X(radius - reach), Y1 = Y(radius - reach), X2 = X(radius + reach), Y2 = Y(radius + reach), Stroke = Text, StrokeThickness = 1.8 };
    }

    /// <summary>사용량 막대. 세로 바는 한도 기간이 얼마나 지났는지를 같은 기준으로 보인다.</summary>
    /// <param name="over">세로 바가 막대의 위아래로 나오는 길이</param>
    internal FrameworkElement Meter(Gauge? gauge, double width, double height = 4, double over = 2)
    {
        var canvas = new Canvas { Width = width, Height = height + 2 * over, VerticalAlignment = VerticalAlignment.Center };
        void Add(double left, double top, double wide, double tall, Brush brush)
        {
            var shape = new Rectangle { Width = wide, Height = tall, Fill = brush, RadiusX = tall / 2, RadiusY = tall / 2 };
            if (wide < tall) (shape.RadiusX, shape.RadiusY) = (wide / 2, wide / 2);
            Canvas.SetLeft(shape, left);
            Canvas.SetTop(shape, top);
            canvas.Children.Add(shape);
        }
        Add(0, over, width, height, Track);
        if (gauge?.Fill is > 0 and var fill) Add(0, over, Math.Max(width * fill, 1), height, LevelFill(gauge.Level));
        var marker = height >= 6 ? 2.5 : 2;
        if (gauge?.Pace is { } pace) Add((width - marker) * pace, 0, marker, height + 2 * over, Pace);
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetAccessibilityView(
            canvas, Microsoft.UI.Xaml.Automation.Peers.AccessibilityView.Raw);
        return canvas;
    }
}

/// <summary>칸을 나란히 놓는 짧은 표현</summary>
internal static class Layout
{
    internal static StackPanel Column(double spacing, params IEnumerable<UIElement?> children) => Stack(Orientation.Vertical, spacing, children);

    internal static StackPanel Row(double spacing, params IEnumerable<UIElement?> children) => Stack(Orientation.Horizontal, spacing, children);

    private static StackPanel Stack(Orientation orientation, double spacing, IEnumerable<UIElement?> children)
    {
        var panel = new StackPanel { Orientation = orientation, Spacing = spacing };
        foreach (var child in children.OfType<UIElement>()) panel.Children.Add(child);
        return panel;
    }

    /// <summary>너비가 null인 칸이 남는 자리를 차지한다.</summary>
    internal static Grid Columns(double spacing, params IEnumerable<(double? Width, UIElement? Child)> cells)
    {
        var grid = new Grid { ColumnSpacing = spacing };
        foreach (var (width, child) in cells)
        {
            grid.ColumnDefinitions.Add(new ColumnDefinition
            {
                Width = width switch { null => new GridLength(1, GridUnitType.Star), 0 => GridLength.Auto, _ => new GridLength(width.Value) },
            });
            if (child is not FrameworkElement element) continue;
            Grid.SetColumn(element, grid.ColumnDefinitions.Count - 1);
            grid.Children.Add(element);
        }
        return grid;
    }

    /// <summary>이름과 바로 옆의 짧은 글. 자리가 모자라면 이름만 줄인다.</summary>
    internal static Grid Pair(double spacing, FrameworkElement name, FrameworkElement? beside) =>
        Columns(beside is null ? 0 : spacing, (null, name), (0, beside)).With(pair => pair.HorizontalAlignment = HorizontalAlignment.Left);

    /// <summary>자르지 않고 모두 보일 때의 너비</summary>
    internal static double NaturalWidth(this FrameworkElement element)
    {
        element.Measure(new Windows.Foundation.Size(double.PositiveInfinity, double.PositiveInfinity));
        return Math.Ceiling(element.DesiredSize.Width);
    }

    internal static T With<T>(this T element, Action<T> change)
    {
        change(element);
        return element;
    }
}
