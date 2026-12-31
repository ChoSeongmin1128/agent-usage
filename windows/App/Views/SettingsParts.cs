using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using static AgentUsage.Layout;

namespace AgentUsage;

/// <summary>설정 화면을 이루는 묶음과 줄. 고르는 부품은 저장된 값을 읽는 함수를 받아, 명령처럼 다른 곳에서 바꾼 것도 <see cref="Refresh"/>로 맞춘다.</summary>
internal sealed class SettingsParts(Look look)
{
    private readonly List<Action> refreshing = [];

    internal void Refresh() => refreshing.ForEach(refresh => refresh());

    private T Follows<T>(T control, Action refresh)
    {
        refreshing.Add(refresh);
        refresh();
        return control;
    }

    internal StackPanel Section(string title, params IEnumerable<UIElement?> lines) => Column(
        6, look.Write(title, TextSize.Body, weight: FontWeights.SemiBold).With(text => AutomationProperties.SetHeadingLevel(text, AutomationHeadingLevel.Level2)),
        Card(lines));

    internal Border Card(params IEnumerable<UIElement?> lines)
    {
        var column = new StackPanel();
        foreach (var line in lines.OfType<UIElement>())
        {
            if (column.Children.Count > 0) column.Children.Add(new Border { Height = 1, Background = look.Line });
            column.Children.Add(new Border { Child = line, Padding = new Thickness(Edge.Side, 8, Edge.Side, 8), MinHeight = 48 });
        }
        return look.CardOf(column);
    }

    internal Grid Line(string title, FrameworkElement control, string? note = null)
    {
        NameParts(control, title);
        control.VerticalAlignment = VerticalAlignment.Center;
        var text = Column(1, look.Write(title, TextSize.Row), note is null ? null : Note(note)).With(column => column.VerticalAlignment = VerticalAlignment.Center);
        return Layout.Columns(12, (null, text), (0, control));
    }

    /// <summary>글이 있는 단추는 무엇을 하는지가 이름에 남아야 하고, 묶음은 단추마다 무엇의 것인지 알아야 한다.</summary>
    private static void NameParts(FrameworkElement control, string title)
    {
        AutomationProperties.SetName(control, control is ContentControl { Content: string action } ? $"{title}, {action}" : title);
        if (control is not StackPanel panel) return;
        foreach (var part in panel.Children.OfType<ContentControl>()) AutomationProperties.SetName(part, $"{title}, {part.Content}");
    }

    internal TextBlock Note(string text) => look.Write(text, TextSize.Detail, look.Label).With(note =>
        (note.TextWrapping, note.TextTrimming, note.IsTextSelectionEnabled) = (TextWrapping.Wrap, TextTrimming.None, true));

    internal ToggleSwitch Switch(Func<bool> read, Action<bool> change)
    {
        var toggle = Switch(read(), change);
        return Follows(toggle, () => toggle.IsOn = read());
    }

    internal static ToggleSwitch Switch(bool isOn, Action<bool> change) => new ToggleSwitch { IsOn = isOn, OnContent = "", OffContent = "", MinWidth = 0, MinHeight = 0, Height = 32, Margin = new Thickness(0, 0, -12, 0) }
        .With(toggle => toggle.Toggled += (_, _) => change(toggle.IsOn));

    internal ComboBox Choice<T>(IReadOnlyList<(T Value, string Title)> choices, Func<T> read, Action<T> change)
    {
        var box = new ComboBox { ItemsSource = choices.Select(choice => choice.Title).ToList(), MinWidth = 130 };
        Follows(box, () => box.SelectedIndex = choices.ToList().FindIndex(choice => EqualityComparer<T>.Default.Equals(choice.Value, read())));
        box.SelectionChanged += (_, _) => change(choices[box.SelectedIndex].Value);
        return box;
    }

    internal Slider Opacity(Func<int> read, Action<int> change)
    {
        var slider = Opacity(read(), change);
        return Follows(slider, () => slider.Value = read());
    }

    /// <summary>떼어 낸 창의 불투명도(%). 배경에만 적용하므로 0이어도 글씨는 남는다.</summary>
    internal static Slider Opacity(int value, Action<int> change) => new Slider { Minimum = 0, Maximum = 100, StepFrequency = 5, Value = value, Width = 160 }
        .With(slider => slider.ValueChanged += (_, changed) => change((int)changed.NewValue));

    /// <summary>여러 개를 켜고 끄는 단추 묶음. 누른 것만 지금 저장된 목록에서 더하거나 뺀다.</summary>
    internal StackPanel Choices<T>(IReadOnlyList<(T Value, string Title)> choices, Func<IReadOnlyList<T>> read, Action<IReadOnlyList<T>> change) => Row(4, choices.Select(choice =>
    {
        var button = new Microsoft.UI.Xaml.Controls.Primitives.ToggleButton { Content = choice.Title, Padding = new Thickness(10, 4, 10, 5), FontSize = TextSize.Body };
        button.Click += (_, _) => change([.. choices.Select(one => one.Value).Where(value => EqualityComparer<T>.Default.Equals(value, choice.Value) ? button.IsChecked == true : read().Contains(value))]);
        return Follows(button, () => button.IsChecked = read().Contains(choice.Value));
    }));
}
