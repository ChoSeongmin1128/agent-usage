namespace AgentUsage;

/// <summary>작업 표시줄에 놓인 단추 하나. 자리는 화면의 픽셀이다.</summary>
public sealed record TaskbarButton(string Id, int Left, int Right);

/// <summary>작업 표시줄에서 앱 단추와 트레이 사이의 빈칸</summary>
public readonly record struct TaskbarGap(int Left, int Right)
{
    private const string Widgets = "WidgetsButton";

    public int Width => Math.Max(0, Right - Left);

    /// <param name="tray">트레이의 왼쪽 끝</param>
    /// <returns>단추를 하나도 읽지 못했으면 어디가 비었는지 알 수 없어 null이다.</returns>
    public static TaskbarGap? Between(IReadOnlyList<TaskbarButton> buttons, int tray)
    {
        var apps = buttons.Where(button => button.Id != Widgets && button.Left < tray).ToList();
        if (apps.Count == 0) return null;
        var left = apps.Max(button => button.Right);
        // 단추를 왼쪽으로 정렬하면 위젯은 단추에서 떨어져 트레이 옆에 놓인다.
        var right = buttons.Where(button => button.Id == Widgets && button.Left >= left).Select(button => button.Left).Append(tray).Min();
        return new(left, right);
    }
}
