using System.Runtime.InteropServices;
using Windows.Win32;
using Windows.Win32.Foundation;
using Windows.Win32.UI.Accessibility;

namespace AgentUsage;

/// <summary>
/// 작업 표시줄에 놓인 단추의 자리. 윈도우 11의 단추는 창이 아니어서 화면 읽기 프로그램이 쓰는 방법으로 읽는다.
/// 탐색기가 답할 때까지 걸리므로 다른 스레드에서 읽고, 다 읽으면 알린다.
/// </summary>
internal sealed class TaskbarButtons(Func<bool> canRead, Action onRead)
{
    private bool isReading;
    private bool isOutdated;

    /// <summary>마지막으로 읽은 단추. 아직 읽지 못했으면 비어 있다.</summary>
    internal IReadOnlyList<TaskbarButton> Current { get; private set; } = [];

    /// <summary>읽는 동안 다시 부르면 끝난 뒤에 한 번 더 읽는다.</summary>
    internal async void Read(HWND taskbar)
    {
        isOutdated = true;
        if (isReading) return;
        isReading = true;
        try
        {
            while (isOutdated && canRead())
            {
                isOutdated = false;
                var found = await Task.Run(() => Find(taskbar));
                // 작업 표시줄이 숨기 시작하면 단추가 일부만 읽힌다. 읽지 못했으면 지금 아는 자리를 그대로 둔다.
                if (!canRead() || found.Count == 0) continue;
                Current = found;
                onRead();
            }
        }
        finally
        {
            isReading = false;
        }
    }

    /// <summary>지금 아는 자리가 더는 맞지 않을 수 있다.</summary>
    internal void Forget() => Current = [];

    private static List<TaskbarButton> Find(HWND taskbar)
    {
        try
        {
            var automation = (IUIAutomation)new CUIAutomation();
            var wanted = automation.CreateCacheRequest();
            wanted.AddProperty(UIA_PROPERTY_ID.UIA_AutomationIdPropertyId);
            wanted.AddProperty(UIA_PROPERTY_ID.UIA_BoundingRectanglePropertyId);
            wanted.AutomationElementMode = AutomationElementMode.AutomationElementMode_None;
            var isButton = automation.CreatePropertyCondition(UIA_PROPERTY_ID.UIA_ControlTypePropertyId, (int)UIA_CONTROLTYPE_ID.UIA_ButtonControlTypeId);
            var found = automation.ElementFromHandle(taskbar).FindAllBuildCache(TreeScope.TreeScope_Descendants, isButton, wanted);
            return [.. Enumerable.Range(0, found.Length).Select(found.GetElement)
                .Select(button => new TaskbarButton(button.CachedAutomationId.ToString(), button.CachedBoundingRectangle.left, button.CachedBoundingRectangle.right))
                .Where(button => button.Right > button.Left)];
        }
        catch (COMException)
        {
            // 탐색기가 다시 시작하거나 답하지 않는다.
            return [];
        }
    }
}
