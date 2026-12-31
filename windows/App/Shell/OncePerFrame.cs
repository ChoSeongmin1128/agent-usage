using Microsoft.UI.Xaml.Media;

namespace AgentUsage;

/// <summary>짧은 사이에 여러 번 부탁해도 다음 화면을 그리기 직전에 한 번만 한다.</summary>
internal sealed class OncePerFrame(Action action)
{
    private bool isAsked;

    internal void Ask()
    {
        if (isAsked) return;
        isAsked = true;
        CompositionTarget.Rendering += Run;
    }

    internal void Cancel()
    {
        CompositionTarget.Rendering -= Run;
        isAsked = false;
    }

    private void Run(object? sender, object frame)
    {
        Cancel();
        action();
    }
}
