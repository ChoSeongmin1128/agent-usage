namespace AgentUsage;

public enum PressEffect { Open, Close, Nothing }

/// <summary>트레이 아이콘이나 작업 표시줄의 숫자를 눌렀을 때 팝오버를 열지 닫을지</summary>
public sealed class PopoverToggle
{
    /// <summary>트레이 아이콘을 누르면 팝오버가 먼저 닫히고 같은 클릭이 이어서 온다. 그 클릭으로 다시 열지 않는다.</summary>
    private static readonly TimeSpan SameClick = TimeSpan.FromMilliseconds(300);
    private TimeSpan? closedAt;

    /// <param name="now">윈도우를 켠 뒤로 지난 시간. 시계를 바꿔도 뒤로 가지 않는다.</param>
    public void Closed(TimeSpan now) => closedAt = now;

    public PressEffect Press(bool isOpen, TimeSpan now) =>
        isOpen ? PressEffect.Close : now - closedAt < SameClick ? PressEffect.Nothing : PressEffect.Open;
}
