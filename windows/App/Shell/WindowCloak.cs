using Microsoft.UI.Xaml.Media;
using Windows.Win32;
using Windows.Win32.Foundation;
using Windows.Win32.Graphics.Dwm;

namespace AgentUsage;

/// <summary>
/// 띄워 둔 창을 가렸다가 내용이 다 그려진 뒤에 보인다.
/// 숨긴 창은 내용을 그리지 않으므로, 숨겼다가 띄우면 빈 창이 먼저 나온다.
/// </summary>
internal sealed class WindowCloak
{
    private readonly HWND window;
    private bool isWanted;
    /// <summary>첫 번째에 새 내용을 그리고, 두 번째에 그것이 화면으로 나가고, 세 번째에는 이미 나와 있다.</summary>
    private const int Frames = 3;
    /// <summary>새 내용을 다 그리기까지 남은 화면 수</summary>
    private int framesLeft;

    internal WindowCloak(HWND window)
    {
        this.window = window;
        Set(isCloaked: true);
    }

    internal bool IsCloaked { get; private set; }

    /// <summary>가렸던 창이 보인 직후</summary>
    internal event Action? Revealed;

    /// <summary>보이게 한다. 새 내용을 그리는 중이면 다 그린 뒤에 보인다.</summary>
    internal void Reveal() => Update(isWanted: true);

    internal void Hide() => Update(isWanted: false);

    /// <summary>내용이 바뀌었다. 이미 보이는 창은 가리지 않는다.</summary>
    internal void ContentChanged()
    {
        // 그리는 사이에 또 바뀌면 먼저 그린 것이 나왔다가 바뀐다. 빈 창은 나오지 않으므로 더 기다리지 않는다.
        if (!IsCloaked || framesLeft > 0) return;
        framesLeft = Frames;
        CompositionTarget.Rendering += Draw;
    }

    /// <summary>듣는 동안에는 바뀐 것이 없어도 화면마다 그리기 직전에 온다.</summary>
    private void Draw(object? sender, object frame)
    {
        if (--framesLeft > 0) return;
        CompositionTarget.Rendering -= Draw;
        Update(isWanted);
    }

    private void Update(bool isWanted)
    {
        this.isWanted = isWanted;
        var isCloaked = !isWanted || framesLeft > 0;
        if (isCloaked == IsCloaked) return;
        Set(isCloaked);
        if (!isCloaked) Revealed?.Invoke();
    }

    private unsafe void Set(bool isCloaked)
    {
        IsCloaked = isCloaked;
        var value = isCloaked ? 1 : 0;
        PInvoke.DwmSetWindowAttribute(window, DWMWINDOWATTRIBUTE.DWMWA_CLOAK, &value, sizeof(int));
    }
}
