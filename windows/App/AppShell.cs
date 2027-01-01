using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.VisualBasic.FileIO;
using Windows.Graphics;
using Windows.Win32;

namespace AgentUsage;

/// <summary>앱의 상태와 창을 만들고 잇는다.</summary>
internal sealed partial class AppShell : IDisposable, IAppActions, IAccountScreen
{
    private readonly AppPaths paths;
    private readonly PreferenceStore preferences;
    private readonly WindowStateStore windowState;
    private readonly UsageMonitor monitor;
    private readonly ManagedLogins logins;
    private readonly AccountLogins signingIn;
    private readonly UsageCore core;
    private readonly AppRequests requests;
    private readonly AccountManager accounts;
    private readonly AccountActions accountActions;
    private readonly ServiceStatusMonitor status;
    private readonly UsageAlerts alerts;
    /// <summary>스토어에서 받은 앱만 있다.</summary>
    private readonly AppUpdates? updates;
    private readonly Notifications notifications = new();

    private readonly Taskbar taskbar = new();
    private readonly BarWindow bar;
    private readonly Panel popover = new(takesFocus: true, isRounded: true, isMovable: true);
    private readonly Panel summary = new(takesFocus: false, isRounded: true);
    private readonly TrayIcon tray;
    private readonly MessageHook messages;
    private readonly uint taskbarCreated = PInvoke.RegisterWindowMessage("TaskbarCreated");
    private readonly OncePerFrame drawing;
    private SettingsWindow? settings;
    private WebLoginWindow? webLogin;
    private readonly SynchronizationContext context = SynchronizationContext.Current!;
    /// <summary>팝오버의 배경. 불투명도만 바뀌면 다시 그리지 않고 이 색만 바꾼다.</summary>
    private readonly SolidColorBrush popoverSurface = new();
    private PopoverView? popoverView;
    /// <summary>팝오버에 딸린 창이 떠 있는지. 다시 그리면 닫히므로 그동안은 그리지 않는다.</summary>
    private bool isHoldingPopover;
    private readonly PopoverToggle toggle = new();
    /// <summary>모두 지우고 끝내는 중. 그사이 새 버전을 설치하지 않는다.</summary>
    private bool isLeaving;
    private bool isDisposed;
    /// <summary>요약이나 팝오버를 띄울 자리의 주인. 작업 표시줄의 숫자나 트레이 아이콘이다.</summary>
    private Func<RectInt32?> anchor;

    internal AppShell(AppPaths paths, IUsageHost host)
    {
        this.paths = paths;
        (preferences, windowState) = (PreferenceStore.Open(paths), new(paths.WindowState));
        core = new UsageCore(paths.Usage, host);
        monitor = new(core, new ActivityMonitor(paths));
        logins = new(paths, new ClaudeCodeCommand(paths), folder =>
            FileSystem.DeleteDirectory(folder, UIOption.OnlyErrorDialogs, RecycleOption.SendToRecycleBin));
        accounts = new(paths, new AccountDirectory(paths, new Antigravity(paths)), core, monitor, logins);
        signingIn = new(accounts, core, link => _ = Windows.System.Launcher.LaunchUriAsync(link), Copy);
        accountActions = new(accounts, signingIn, monitor, this);
        requests = new(core, preferences, accounts, signingIn, monitor, accountActions, this, this);
        status = new(core);
        alerts = new(paths.AlertMemory, notifications.Show);
        drawing = new(DrawNow);
        bar = new(taskbar);
        tray = new(bar.Handle);
        if (AppPackage.IsPresent) updates = new(new StoreUpdates(bar.Handle), () => !isLeaving && settings is null && !accountActions.IsBusy && (!popover.IsOpen || windowState.Current.IsDetached), Task.Delay(AppUpdates.ComesBackAfter));
        anchor = () => tray.Bounds;
        messages = new(bar.Handle, (message, first, second) =>
        {
            if (message == taskbarCreated)
            {
                taskbar.Watch();
                tray.Add();
                Draw();
            }
            // 밝기, 글꼴 크기, 화면 구성이 바뀌었을 때
            if (message is PInvoke.WM_SETTINGCHANGE or PInvoke.WM_DISPLAYCHANGE) Draw();
            taskbar.Handle(message, first);
            return tray.Handle(message, second) ? new(0) : null;
        });
        taskbar.Listen(bar.Handle);
        Connect();
    }

    private void Connect()
    {
        monitor.BeforeCheck = accounts.Find;
        monitor.Read += (account, reading) => alerts.Read(account, reading, preferences.Current.Alerts);
        monitor.Changed += Draw;
        status.Changed += Draw;
        preferences.Changed += Draw;
        accounts.Changed += Draw;
        monitor.OwnerChanged += () => _ = accounts.Find();
        // 설정 창을 닫은 뒤에 로그인이 끝나면 미뤄 둔 업데이트를 한다.
        signingIn.Changed += UpdateIfIdle;
        accounts.Reverted += message => notifications.Show(Say("터미널 로그인이 바뀌었습니다", "The terminal login changed"), message);
        notifications.Clicked += () => Toggle(() => tray.Bounds, onlyOpens: true);

        tray.Clicked += () => Toggle(() => tray.Bounds);
        tray.MenuRequested += ShowMenu;
        tray.HoverChanged += isOver =>
        {
            if (isOver) OpenSummary(() => tray.Bounds); else CloseSummary();
        };
        bar.Clicked += () => Toggle(() => bar.Bounds);
        bar.MenuRequested += ShowMenu;
        bar.HoverChanged += isOver =>
        {
            if (isOver) OpenSummary(() => bar.Bounds); else CloseSummary();
        };
        // 보통 0.05초다. 눈에 띄게 늦으면 자세한 로그를 켜지 않았어도 남긴다.
        popover.Shown += took => _ = core.Log(Say("화면", "screen"), Say($"팝오버가 {took.TotalMilliseconds:0}ms 뒤에 보임", $"popover shown after {took.TotalMilliseconds:0}ms"), isDetailed: took < TimeSpan.FromMilliseconds(200));
        popover.Deactivated += () =>
        {
            if (!windowState.Current.IsDetached && !popover.IsMoving) ClosePopover();
        };
        popover.Escaped += () =>
        {
            if (!windowState.Current.IsDetached) ClosePopover();
        };
        popover.PointerOverChanged += () =>
        {
            if (popoverView is not null) popoverView.IsPointerOver = popover.IsPointerOver;
        };
        // 끌면 그 자리에 떨어져 나온다.
        popover.Moved += Detach;
    }

    internal async Task Start()
    {
        _ = core.Log(Say("앱", "app"), Say($"켬 {System.Reflection.Assembly.GetExecutingAssembly().GetName().Version!.ToString(3)}, 윈도우 {Environment.OSVersion.Version.Build}", $"opened {System.Reflection.Assembly.GetExecutingAssembly().GetName().Version!.ToString(3)}, Windows {Environment.OSVersion.Version.Build}"));
        logins.CleanUp();
        var recovery = await accounts.RecoverSwitch();
        await monitor.Start();
        await accounts.Find();
        await requests.Start();
        status.Start();
        updates?.Start();
        Draw();
        if (windowState.Current is { IsDetached: true, IsOpen: true }) OpenPopover(activates: false);
        // 켜도 창이 없는 앱이라 어디에 있는지 알기 어렵다. 처음이거나 볼 계정이 없으면 앱이 있는 자리에서 연다.
        else if (!windowState.Current.IsWelcomed || accounts.Entries.Count == 0) Toggle(() => bar.Bounds ?? tray.Bounds, onlyOpens: true);
        await accountActions.SettleInterruptedSwitch(recovery);
    }

    /// <summary>창을 닫고 다른 창을 여는 사이에 설치를 시작하지 않게, 하던 일이 끝난 뒤에 본다.</summary>
    private void UpdateIfIdle() => context.Post(_ => updates?.InstallIfIdle(), null);

    /// <summary>끝내기 전에 부른다.</summary>
    internal async Task Stop()
    {
        requests.Dispose();
        await signingIn.Stop();
        await accounts.Stop();
        await core.Log(Say("앱", "app"), Say("끝냄", "quit"));
    }

    // 그리기

    private IReadOnlyList<AccountRow> Rows => monitor.Rows(preferences.Current.Style);

    /// <summary>값이 바뀔 때마다 부른다. 팝오버를 열면 잇달아 열 번쯤 바뀐다.</summary>
    private void Draw() => drawing.Ask();

    /// <summary>열린 창 가운데 내용이 달라진 것만 다시 그린다.</summary>
    private void DrawNow()
    {
        var rows = Rows;
        bar.Update(rows, preferences.Current);
        if (popover.IsOpen) DrawPopover(rows);
        if (summary.IsOpen) DrawSummary(rows);
        settings?.Update(rows);
    }

    private PopoverContent Content(IReadOnlyList<AccountRow> rows) =>
        new(rows, preferences.Current, windowState.Current.Service, windowState.Current.IsDetached, status.Issues,
            [.. accounts.Missing.Where(one => one.IsShown).Select(one => one.Service)], windowState.Current.IsWelcomed ? null : StartupEntry.IsOn);

    private void DrawPopover(IReadOnlyList<AccountRow> rows)
    {
        var (content, look) = (Content(rows), new Look(Taskbar.AreAppsDark));
        // 떼어 낸 창만 배경을 비춘다. 글씨는 그대로 두어 읽을 수 있게 한다.
        var opacity = content.IsDetached ? content.Preferences.DetachedOpacity / 100.0 : 1;
        popoverSurface.Color = ((SolidColorBrush)look.Surface).Color with { A = (byte)Math.Round(255 * opacity) };
        if (isHoldingPopover || popover.IsMoving || !popover.IsNew(content with { Preferences = content.Preferences with { DetachedOpacity = 100 } }, look.IsDark)) return;
        // 다시 그리면 초점이 사라지므로 같은 일을 하는 단추에 되돌린다. 지운 단추의 초점 상태는 읽을 수 없어 미리 적어 둔다.
        var focused = popover.Content is { XamlRoot: { } root } ? FocusManager.GetFocusedElement(root) as Control : null;
        var (key, focus) = focused is null ? ("", FocusState.Unfocused) : (KeyOf(focused), focused.FocusState);
        var screen = DisplayArea.GetFromPoint(popover.Position, DisplayAreaFallback.Primary).WorkArea;
        popoverView = new PopoverView(content, look, PopoverActions, Math.Min(620, screen.Height / popover.Scale - PopoverView.FixedHeight), screen.Width / popover.Scale - 24);
        var view = popoverView.Make();
        popoverView.IsPointerOver = popover.IsPointerOver;
        popover.UseBorder(look);
        popover.Fill(new Border { Background = popoverSurface, Child = view, RequestedTheme = look.Theme });
        if (key.Length == 0 || focus == FocusState.Unfocused) return;
        view.UpdateLayout();
        Find(view, key)?.Focus(focus);
    }

    /// <summary>이름은 고르거나 값이 바뀌면 달라지고 서로 같을 수도 있어, 단추가 하는 일로 찾는다.</summary>
    private static string KeyOf(Control control) => AutomationProperties.GetAutomationId(control) is { Length: > 0 } id ? id : AutomationProperties.GetName(control);

    private static Control? Find(DependencyObject parent, string key)
    {
        for (var index = 0; index < VisualTreeHelper.GetChildrenCount(parent); index++)
        {
            var child = VisualTreeHelper.GetChild(parent, index);
            if (child is Control control && KeyOf(control) == key) return control;
            if (Find(child, key) is { } found) return found;
        }
        return null;
    }

    private void DrawSummary(IReadOnlyList<AccountRow> rows)
    {
        var (content, look) = (Content(rows), new Look(Taskbar.AreAppsDark));
        if (!summary.IsNew(content, look.IsDark)) return;
        summary.UseBorder(look);
        summary.Fill(new Border { Background = look.Surface, Child = new SummaryView(content, look).Make() });
    }

    // 팝오버

    private PopoverActions PopoverActions => new(
        () => _ = monitor.Refresh(),
        account => _ = monitor.SelectForBar(account),
        service =>
        {
            windowState.Change(state => state with { Service = service });
            Draw();
        },
        ShowSettings, ShowAccounts, Detach, CloseDetached, () => preferences.Current.DetachedOpacity, percent => preferences.Change(now => now with { DetachedOpacity = percent }),
        isHolding =>
        {
            isHoldingPopover = isHolding;
            if (!isHolding) Draw();
        },
        new(
            service => accountActions.SignIn(service), service => _ = accounts.Hide(service), accountActions.Fix, account => _ = accounts.Show(account, false),
            isOn =>
            {
                StartupEntry.IsOn = isOn;
                // 윈도우가 막았으면 스위치를 되돌린다.
                popover.Forget();
                Draw();
            },
            () => ShowSettings(showsPreferences: true)));

    internal void Note(string text) => _ = core.Log(Say("앱", "app"), text);

    // 계정을 다룰 때 필요한 창. 물음은 설정 창에 띄운다.

    public void ShowAccounts()
    {
        ShowSettings();
        settings!.ShowAccounts();
    }

    Task<Consent> IAccountScreen.Ask(Confirmation confirmation)
    {
        ShowSettings();
        return settings!.Ask(confirmation);
    }

    Task<string?> IAccountScreen.ChooseFolder(string variable)
    {
        ShowSettings();
        return settings!.ChooseFolder(variable);
    }

    bool IAccountScreen.IsSigningInToWeb => webLogin is not null;

    void IAccountScreen.SignInToWeb(Account? expected, bool asksForKey)
    {
        // 확인하는 계정이 다르면 하던 로그인을 버리고 새로 연다.
        if (webLogin is not null && webLogin.Account != expected?.Id) webLogin.Close();
        if (webLogin is null)
        {
            var window = webLogin = new(paths.WebView, expected?.Id, (key, cancellation) => accounts.ConnectWeb(key, expected, cancellation));
            window.Closed += () =>
            {
                if (webLogin == window) webLogin = null;
                UpdateIfIdle();
            };
        }
        webLogin.Open(asksForKey);
    }

    void IAccountScreen.Erase(Func<string, Task>? failed)
    {
        isLeaving = true;
        StartupEntry.IsOn = false;
        webLogin?.Close();
        settings?.Close();
        ((App)Application.Current).Quit(() => Erase(failed));
    }

    // 계정과 상관없이 명령이 시키는 일

    bool IAppActions.CheckForUpdates()
    {
        if (updates is null) return false;
        ShowSettings();
        settings!.CheckForUpdates();
        return true;
    }

    bool IAppActions.OpensAtLogin
    {
        get => StartupEntry.IsOn;
        set => StartupEntry.IsOn = value;
    }

    string? IAppActions.StartupNote => StartupEntry.Note;

    private static void Copy(string text)
    {
        var data = new Windows.ApplicationModel.DataTransfer.DataPackage();
        data.SetText(text);
        Windows.ApplicationModel.DataTransfer.Clipboard.SetContent(data);
        // 앱을 끝낸 뒤에도 붙여 넣을 수 있게 한다.
        Windows.ApplicationModel.DataTransfer.Clipboard.Flush();
    }

    private static TimeSpan Uptime => TimeSpan.FromMilliseconds(Environment.TickCount64);

    private void Toggle(Func<RectInt32?> anchor, bool onlyOpens = false)
    {
        CloseSummary();
        var effect = onlyOpens ? PressEffect.Open : toggle.Press(popover.IsOpen, Uptime);
        if (effect == PressEffect.Close) ClosePopover();
        if (effect != PressEffect.Open || popover.IsOpen) return;
        this.anchor = anchor;
        OpenPopover(activates: true);
    }

    private async void OpenPopover(bool activates)
    {
        DrawPopover(Rows);
        popover.Open(PlacePopover, activates, windowState.Current.IsDetached ? null : taskbar.SlideStart);
        SavePopover(isOpen: true);
        await accounts.Find();
        await monitor.Refresh(access: Access.Open);
    }

    private void ClosePopover()
    {
        if (!popover.IsOpen) return;
        isHoldingPopover = false;
        popover.Close();
        toggle.Closed(Uptime);
        SavePopover(isOpen: false);
        UpdateIfIdle();
    }

    private void SavePopover(bool isOpen)
    {
        windowState.Change(state => state with { IsOpen = isOpen, IsWelcomed = state.IsWelcomed || !isOpen });
        // 떼어 낸 창은 늘 열려 있으므로 보고 있는 것으로 치면 계속 자주 묻게 된다. 연 직후에만 자주 묻는다.
        monitor.PopoverChanged(isOpen);
        if (isOpen && windowState.Current.IsDetached) monitor.PopoverChanged(false);
    }

    /// <summary>지금 자리에 늘 떠 있게 한다. 이미 떼어 낸 창이면 옮긴 자리만 기억한다.</summary>
    private void Detach()
    {
        windowState.Change(state => state with { IsDetached = true, X = popover.Position.X, Y = popover.Position.Y });
        monitor.PopoverChanged(false);
        Draw();
        popover.Fit();
    }

    /// <summary>작업 표시줄의 숫자를 눌러 숨긴 것과 달리, 다음에는 다시 작업 표시줄에서 열린다.</summary>
    private void CloseDetached()
    {
        ClosePopover();
        windowState.Change(state => state with { IsDetached = false, X = null, Y = null });
    }

    private PointInt32? PlacePopover(SizeInt32 size)
    {
        var state = windowState.Current;
        if (state is { IsDetached: true, X: { } x, Y: { } y }) return WindowPlace.Inside(new(x, y), size, DisplayArea.GetFromPoint(new(x, y), DisplayAreaFallback.Nearest).WorkArea);
        return Above(anchor(), size);
    }

    /// <summary>누른 자리의 바로 위 가운데. 화면 끝과는 윈도우 11의 알림 창만큼 띄운다.</summary>
    private PointInt32 Above(RectInt32? pressed, SizeInt32 size) => WindowPlace.Above(pressed, size, taskbar.FreeArea, (int)(12 * taskbar.Scale));

    // 요약

    /// <summary>팝오버에 같은 내용이 있으므로 열려 있으면 띄우지 않는다.</summary>
    private void OpenSummary(Func<RectInt32?> anchor)
    {
        if (popover.IsOpen || summary.IsOpen || monitor.Accounts.Count == 0) return;
        DrawSummary(Rows);
        summary.Open(size => Above(anchor(), size), activates: false);
    }

    private void CloseSummary() => summary.Close();

    // 메뉴와 설정

    private void ShowMenu()
    {
        CloseSummary();
        var lines = new List<MenuLine>();
        // 먼저 연결해야 하는 계정은 골라도 작업 표시줄에 보일 값이 없다.
        foreach (var candidates in Rows.Where(row => !row.NeedsConnecting).GroupBy(row => row.Account.Service).Where(group => group.Count() > 1))
        {
            lines.Add(new(candidates.Key.DisplayName()));
            lines.AddRange(candidates.Select(row => new MenuLine(row.Account.Name, () => _ = monitor.SelectForBar(row.Account), row.IsInMenuBar)));
        }
        if (lines.Count > 0) lines.Add(new());
        lines.Add(new(Say("새로고침", "Refresh"), () => _ = monitor.Refresh()));
        lines.Add(new(Say("설정", "Settings"), ShowSettings));
        if (updates is { IsReady: true }) lines.Add(new(Say("새 버전으로 업데이트", "Install Update"), () => _ = updates.Install()));
        lines.Add(new());
        lines.Add(new(Say("AgentUsage 종료", "Quit AgentUsage"), () => ((App)Application.Current).Quit()));
        NativeMenu.Show(bar.Handle, lines, Taskbar.IsDark);
    }

    internal void ShowSettings() => ShowSettings(showsPreferences: false);

    private void ShowSettings(bool showsPreferences)
    {
        if (!windowState.Current.IsDetached) ClosePopover();
        if (settings is null)
        {
            settings = new(core, preferences, accounts, signingIn, monitor, accountActions, () => notifications.IsDenied && preferences.Current.Alerts.WantsAny, updates);
            settings.Closed += () =>
            {
                settings = null;
                UpdateIfIdle();
            };
        }
        settings.Update(Rows);
        settings.Show(showsPreferences);
        _ = accounts.Find();
    }

    /// <summary>저장한 것을 휴지통으로 옮긴다. 파일을 쓰던 일이 모두 멈춘 뒤에 부른다.</summary>
    private async Task Erase(Func<string, Task>? failed)
    {
        while (monitor.Checking.Count > 0) await Task.Delay(200);
        try
        {
            FileSystem.DeleteDirectory(paths.Data, UIOption.OnlyErrorDialogs, RecycleOption.SendToRecycleBin);
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException or OperationCanceledException)
        {
            var problem = Say("저장한 파일을 지우지 못했습니다. 앱을 다시 켜고 설정에서 다시 시도하세요.", "Some saved files couldn't be erased. Open the app again and try once more in Settings.");
            if (failed is not null) await failed(problem);
            NativeAlert.Show(Say("모두 지우지 못했습니다", "Couldn't erase everything"), problem);
        }
    }

    public void Dispose()
    {
        if (isDisposed) return;
        isDisposed = true;
        drawing.Cancel();
        messages.Dispose();
        tray.Dispose();
        taskbar.Dispose();
        status.Dispose();
        updates?.Dispose();
        monitor.Dispose();
        notifications.Dispose();
    }
}
