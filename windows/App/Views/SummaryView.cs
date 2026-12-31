using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using static AgentUsage.Layout;

namespace AgentUsage;

/// <summary>작업 표시줄의 숫자에 마우스를 올리면 보이는 요약. 거기에 있는 계정마다 한 줄이고, 알릴 것이 있을 때만 줄이 는다.</summary>
internal sealed class SummaryView(PopoverContent content, Look look)
{
    internal FrameworkElement Make()
    {
        var rows = content.Rows.Where(row => row.IsInMenuBar).ToList();
        var columns = new[] { ScreenItem.FiveHour, ScreenItem.Weekly }.Where(content.Preferences.PopoverItems.Contains).ToList();
        var grid = new Grid { ColumnSpacing = 10, RowSpacing = 3 };
        for (var index = 0; index <= columns.Count; index++) grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        foreach (var row in rows)
        {
            Place(grid, 0, Row(5, look.Logo(row.Account.Service, 12), look.Write(row.Account.Name, TextSize.Detail, weight: FontWeights.Medium).With(name => name.MaxWidth = 180)), isNewLine: true);
            for (var index = 0; index < columns.Count; index++)
            {
                if ((columns[index] == ScreenItem.FiveHour ? row.FiveHour : row.Weekly) is { } gauge)
                    Place(grid, index + 1, Row(3, look.Write(gauge.ShortTitle, TextSize.Metadata, look.Label), look.Percent(gauge, 12), look.Write(gauge.ResetOrReason, TextSize.Metadata, look.Label)));
            }
            if (row.SummaryNote is not { } note) continue;
            Place(grid, 0, look.Write(note.Text, TextSize.Metadata, note.IsWarning ? look.Warning : look.Label).With(text =>
            {
                text.Margin = new Thickness(17, 0, 0, 0);
                Grid.SetColumnSpan(text, columns.Count + 1);
            }), isNewLine: true);
        }
        var issues = Services.All.Where(content.Issues.ContainsKey).Select(service =>
            look.Issue(service, content.Issues[service], 11).With(line => (line.MaxWidth, line.HorizontalAlignment) = (300, HorizontalAlignment.Left)));
        return Column(4, [rows.Count == 0 ? look.Write(Say("연결된 계정 없음", "No connected accounts"), TextSize.Detail) : grid, .. issues]).With(panel =>
        {
            panel.Margin = new Thickness(10, 8, 10, 8);
            panel.RequestedTheme = look.Theme;
        });
    }

    private static void Place(Grid grid, int column, FrameworkElement element, bool isNewLine = false)
    {
        if (isNewLine) grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        Grid.SetRow(element, grid.RowDefinitions.Count - 1);
        Grid.SetColumn(element, column);
        grid.Children.Add(element);
    }
}
