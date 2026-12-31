using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Windows.Graphics;
using Windows.Win32.Foundation;

namespace AgentUsage;

/// <summary>
/// 작업 표시줄에 얹은 표시. 앱 단추와 트레이 사이의 빈칸에 들어가는 만큼만 보이고, 들어갈 수 없으면 숨는다.
/// 누른 것과 마우스를 올린 것은 트레이 아이콘과 같게 알린다.
/// </summary>
internal sealed class BarWindow
{
    private readonly Taskbar taskbar;
    private readonly Panel panel = new(takesFocus: false, isRounded: false);
    private readonly DispatcherTimer hovering = new() { Interval = TimeSpan.FromMilliseconds(500) };
    private FirstFitting? view;
    private Border? highlight;
    private Look look = new(Taskbar.IsDark);
    private bool isHovered;

    internal BarWindow(Taskbar taskbar)
    {
        this.taskbar = taskbar;
        taskbar.Changed += () =>
        {
            if (panel.IsOpen) Place();
        };
        hovering.Tick += (_, _) =>
        {
            hovering.Stop();
            isHovered = true;
            HoverChanged?.Invoke(true);
        };
        panel.PointerOverChanged += () =>
        {
            Highlight();
            if (panel.IsPointerOver) hovering.Start(); else Leave();
        };
    }

    internal event Action? Clicked;
    internal event Action? MenuRequested;
    internal event Action<bool>? HoverChanged;

    internal HWND Handle => panel.Handle;
    internal RectInt32? Bounds => panel.Bounds;

    internal void Update(IReadOnlyList<AccountRow> rows, AppPreferences preferences)
    {
        if (!preferences.ShowsBar || rows.All(row => !row.IsInMenuBar))
        {
            Leave();
            panel.Close();
            return;
        }
        var height = (taskbar.Bounds?.Height ?? 48) / taskbar.Scale;
        var bars = rows.Select(row => new { row.Account.Id, row.IsInMenuBar, row.Bar, row.StaleReason });
        if (panel.IsNew(bars, preferences, Taskbar.IsDark, height)) Draw(rows, preferences, height);
        Place();
    }

    private void Draw(IReadOnlyList<AccountRow> rows, AppPreferences preferences, double height)
    {
        look = new Look(Taskbar.IsDark);
        view = new BarView(rows, preferences, look).Make().With(view => view.Margin = new Thickness(8, 0, 12, 0));
        highlight = new Border { CornerRadius = new CornerRadius(4), Margin = new Thickness(0, 4, 4, 4) };
        Highlight();
        var button = new Grid { Height = height, Background = look.Fill(0) };
        button.Children.Add(highlight);
        button.Children.Add(view);
        AutomationProperties.SetName(button, BarView.Spoken(rows));
        button.Tapped += (_, _) => Press(Clicked);
        button.RightTapped += (_, _) => Press(MenuRequested);
        panel.Fill(button);
    }

    private void Highlight()
    {
        if (highlight is not null) highlight.Background = look.Fill(panel.IsPointerOver ? 0.08 : 0);
    }

    private void Place()
    {
        // 내용은 이 폭에 들어가는 모습을 스스로 고른다.
        if (taskbar.Gap is { } gap && panel.Content is { } content) content.MaxWidth = Math.Floor(gap.Width / panel.Scale);
        if (panel.IsOpen ? panel.Fit() : panel.Open(Beside, activates: false)) return;
        Leave();
    }

    /// <summary>빈칸의 오른쪽 끝</summary>
    private PointInt32? Beside(SizeInt32 size) => taskbar.Gap is { } gap && view?.Shown is not null && size.Width <= gap.Width
        ? new(gap.X + gap.Width - size.Width, gap.Y + (gap.Height - size.Height) / 2) : null;

    private void Press(Action? action)
    {
        hovering.Stop();
        action?.Invoke();
    }

    /// <summary>마우스를 올린 채로 숨으면 나갔다는 알림이 오지 않는다.</summary>
    private void Leave()
    {
        hovering.Stop();
        if (!isHovered) return;
        isHovered = false;
        HoverChanged?.Invoke(false);
    }
}
