using System.Runtime.InteropServices;
using Windows.Win32;
using Windows.Win32.Foundation;
using Windows.Win32.UI.WindowsAndMessaging;

namespace AgentUsage;

/// <summary>오른쪽 단추 메뉴 한 줄. <paramref name="Run"/>이 없으면 제목이고, 글까지 없으면 구분선이다.</summary>
internal sealed record MenuLine(string? Text = null, Action? Run = null, bool IsChecked = false);

/// <summary>마우스 자리에 뜨는 윈도우 기본 메뉴</summary>
internal static partial class NativeMenu
{
    /// <summary>고른 일을 실행한다. 메뉴가 닫힐 때까지 돌아오지 않지만 그동안에도 창의 메시지는 처리된다.</summary>
    internal static void Show(HWND owner, IReadOnlyList<MenuLine> lines, bool isDark)
    {
        UseTheme(isDark);
        using var menu = PInvoke.CreatePopupMenu_SafeHandle();
        for (var index = 0; index < lines.Count; index++)
        {
            var line = lines[index];
            var flags = line switch
            {
                { Text: null } => MENU_ITEM_FLAGS.MF_SEPARATOR,
                { Run: null } => MENU_ITEM_FLAGS.MF_STRING | MENU_ITEM_FLAGS.MF_GRAYED,
                { IsChecked: true } => MENU_ITEM_FLAGS.MF_STRING | MENU_ITEM_FLAGS.MF_CHECKED,
                _ => MENU_ITEM_FLAGS.MF_STRING,
            };
            // 이름의 &는 밑줄로 읽힌다.
            PInvoke.AppendMenu(menu, flags, (nuint)(index + 1), line.Text?.Replace("&", "&&"));
        }
        PInvoke.GetCursorPos(out var cursor);
        // 앞에 있지 않은 창의 메뉴는 밖을 눌러도 닫히지 않는다.
        PInvoke.SetForegroundWindow(owner);
        const TRACK_POPUP_MENU_FLAGS choose = TRACK_POPUP_MENU_FLAGS.TPM_RETURNCMD | TRACK_POPUP_MENU_FLAGS.TPM_NONOTIFY | TRACK_POPUP_MENU_FLAGS.TPM_RIGHTBUTTON | TRACK_POPUP_MENU_FLAGS.TPM_BOTTOMALIGN;
        int chosen;
        unsafe
        {
            chosen = PInvoke.TrackPopupMenuEx(menu, (uint)choose, cursor.X, cursor.Y, owner, null);
        }
        PInvoke.PostMessage(owner, PInvoke.WM_NULL, 0, 0);
        if (chosen > 0) lines[chosen - 1].Run?.Invoke();
    }

    /// <summary>기본 메뉴를 어둡게 그리는 공개된 방법이 없다. 이 함수가 없는 버전에서는 밝은 메뉴가 나온다.</summary>
    private static void UseTheme(bool isDark)
    {
        try
        {
            _ = SetPreferredAppMode(isDark ? 2 : 3);
            FlushMenuThemes();
        }
        catch (EntryPointNotFoundException)
        {
        }
    }

    [LibraryImport("uxtheme.dll", EntryPoint = "#135")]
    private static partial int SetPreferredAppMode(int mode);

    [LibraryImport("uxtheme.dll", EntryPoint = "#136")]
    private static partial void FlushMenuThemes();
}
