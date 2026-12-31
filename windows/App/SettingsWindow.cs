using System.Reflection;
using System.Text.Json;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.Windows.Storage.Pickers;

namespace AgentUsage;

/// <summary>설정 창. 계정과 설정 두 화면뿐이다.</summary>
internal sealed class SettingsWindow
{
    private readonly Func<bool> areAlertsDenied;
    private readonly AppUpdates? updates;
    private readonly PreferenceStore preferences;
    private readonly AccountManager accounts;
    private readonly UsageMonitor monitor;
    private readonly AccountLogins logins;
    private readonly AccountActions actions;
    private readonly UsageCore core;
    private readonly Window window;
    private readonly SelectorBar tabs = new() { HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 4, 0, 8) };
    private readonly ScrollViewer page = new() { Padding = new Thickness(24, 0, 24, 24), HorizontalScrollMode = ScrollMode.Disabled };
    private readonly Grid root = new();
    private IReadOnlyList<AccountRow> rows = [];
    private PreferencesView? form;
    private string? drawn;
    /// <summary>메뉴나 물음이 떠 있는 동안에는 목록을 다시 그리지 않는다. 다시 그리면 메뉴가 닫힌다.</summary>
    private bool isBusy;
    private readonly TaskCompletionSource closing = new();

    internal SettingsWindow(UsageCore core, PreferenceStore preferences, AccountManager accounts, AccountLogins logins, UsageMonitor monitor, AccountActions actions, Func<bool> areAlertsDenied, AppUpdates? updates)
    {
        (this.actions, this.areAlertsDenied, this.updates) = (actions, areAlertsDenied, updates);
        (this.core, this.preferences, this.accounts, this.logins, this.monitor) = (core, preferences, accounts, logins, monitor);
        window = new Window { Title = AppPaths.AppName, Content = root, SystemBackdrop = new MicaBackdrop() };
        window.AppWindow.TitleBar.PreferredTheme = TitleBarTheme.UseDefaultAppMode;
        window.AppWindow.SetIcon(Path.Combine(AppContext.BaseDirectory, "Assets", "app.ico"));
        var scale = Windows.Win32.PInvoke.GetDpiForWindow((Windows.Win32.Foundation.HWND)WinRT.Interop.WindowNative.GetWindowHandle(window)) / 96.0;
        window.AppWindow.Resize(new((int)(600 * scale), (int)(720 * scale)));
        if (window.AppWindow.Presenter is OverlappedPresenter presenter)
            (presenter.PreferredMinimumWidth, presenter.PreferredMinimumHeight) = ((int)(520 * scale), (int)(420 * scale));
        foreach (var title in new[] { Say("계정", "Accounts"), Say("설정", "Settings") }) tabs.Items.Add(new SelectorBarItem { Text = title });
        tabs.SelectedItem = tabs.Items[0];
        tabs.SelectionChanged += (_, _) => Draw(isNewPage: true);
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        root.RowDefinitions.Add(new RowDefinition());
        Grid.SetRow(page, 1);
        root.PreviewKeyDown += (_, key) =>
        {
            if (key.Key == Windows.System.VirtualKey.Menu) form?.ShowLog();
        };
        root.Children.Add(tabs);
        root.Children.Add(page);
        logins.Changed += DrawAccounts;
        // 적는 동안 미뤄 둔 것을 그린다. 초점이 옮겨 간 뒤에 봐야 한다.
        page.LostFocus += (_, _) => window.DispatcherQueue.TryEnqueue(DrawAccounts);
        window.Closed += (_, _) =>
        {
            logins.Changed -= DrawAccounts;
            closing.SetResult();
            logins.ForgetAdded();
            Closed?.Invoke();
        };
        _ = accounts.FindOrganizations();
        // 터미널에서 로그인하거나 윈도우 설정을 바꾸고 돌아왔을 때 다시 본다.
        window.Activated += (_, change) =>
        {
            if (change.WindowActivationState != WindowActivationState.Deactivated) _ = ReadAgain();
        };
    }

    internal event Action? Closed;

    private async Task ReadAgain()
    {
        await ReadLog();
        await accounts.Find();
        if (rows.Any(row => row.Fix is not null)) await monitor.Refresh(access: Access.Open);
    }

    private DetailedLog? log;

    /// <summary>에이전트가 명령으로 켰을 수도 있다.</summary>
    private async Task ReadLog()
    {
        var before = log?.Remaining;
        log = await core.ReadDetailedLog();
        if (log?.Remaining != before && form is not null) Draw(isNewPage: true);
    }

    private async void SetDetailedLog(bool isOn)
    {
        await core.SetDetailedLog(isOn);
        await ReadLog();
    }

    private async void SaveLog()
    {
        var picker = new FileSavePicker(window.AppWindow.Id) { SuggestedFileName = Say("AgentUsage 로그", "AgentUsage Log"), DefaultFileExtension = ".txt" };
        picker.FileTypeChoices.Add(Say("텍스트", "Text"), [".txt"]);
        if (await picker.PickSaveFileAsync() is not { } file) return;
        await File.WriteAllLinesAsync(file.Path, await core.LogLines(int.MaxValue));
    }

#if DEBUG
    /// <summary>그림자 자리를 뺀 창의 자리</summary>
    internal Windows.Graphics.RectInt32 Bounds => new(window.AppWindow.Position.X + 12, window.AppWindow.Position.Y, window.AppWindow.Size.Width - 24, 700);

    /// <summary>숨은 작업 표시줄이 올라오게 한다.</summary>
    internal unsafe void Flash()
    {
        window.AppWindow.Hide();
        window.AppWindow.Show(activateWindow: false);
        Windows.Win32.PInvoke.FlashWindowEx(new Windows.Win32.UI.WindowsAndMessaging.FLASHWINFO
        {
            cbSize = (uint)sizeof(Windows.Win32.UI.WindowsAndMessaging.FLASHWINFO), uCount = 5,
            hwnd = (Windows.Win32.Foundation.HWND)WinRT.Interop.WindowNative.GetWindowHandle(window),
            dwFlags = Windows.Win32.UI.WindowsAndMessaging.FLASHWINFO_FLAGS.FLASHW_ALL,
        });
    }
#endif

    internal void Close() => window.Close();

    internal void ShowAccounts() => tabs.SelectedItem = tabs.Items[0];

    internal void Show(bool showsPreferences = false)
    {
        if (showsPreferences) tabs.SelectedItem = tabs.Items[1];
        window.Activate();
        window.AppWindow.MoveInZOrderAtTop();
    }

    internal void Update(IReadOnlyList<AccountRow> rows)
    {
        this.rows = rows;
        Draw(isNewPage: false);
    }

    private void Draw(bool isNewPage)
    {
        var look = new Look(Taskbar.AreAppsDark);
        if (root.RequestedTheme != look.Theme) (root.RequestedTheme, isNewPage) = (look.Theme, true);
        if (tabs.SelectedItem == tabs.Items[1])
        {
            if (isNewPage || form is null)
            {
                form = new(preferences, look, new Look(Taskbar.IsDark), SystemState());
                page.Content = form.Root;
            }
            form.Update(rows);
            return;
        }
        // 이름이나 코드를 적는 동안 다시 그리면 적던 글이 사라진다. 미뤄도 새 화면은 잊지 않는다.
        if (isBusy || !isNewPage && IsWriting)
        {
            if (isNewPage) drawn = null;
            return;
        }
        form = null;
        // 숨긴 계정은 조회하지 않지만 지난 값은 보인다.
        var hidden = accounts.Entries.Where(entry => !entry.IsShown).Select(entry => entry.Account).ToList();
        var known = rows.Concat(monitor.Rows(hidden, preferences.Current.Style)).ToDictionary(row => row.Account.Id);
        var lines = accounts.Entries.Where(entry => known.ContainsKey(entry.Account.Id)).Select(entry => new AccountSetting(
            known[entry.Account.Id], entry.IsShown, UseOf(entry), accounts.Alias(entry.Account), accounts.Removable(entry.Account).Count > 0,
            logins.Added.Contains(entry.Account.Id))).ToList();
        var text = JsonSerializer.Serialize(new object[] { lines, logins.Lines });
        if (!isNewPage && text == drawn) return;
        drawn = text;
        page.Content = new AccountsView(lines, logins.Lines, look, Actions).Make();
    }

    private void DrawAccounts()
    {
        if (!closing.Task.IsCompleted) Draw(isNewPage: false);
    }

    /// <summary>다시 그려도 남아 있을 칸에 적고 있는지. 로그인이 끝나 사라질 칸이면 바로 다시 그린다.</summary>
    private bool IsWriting => root.XamlRoot is { } shown && Microsoft.UI.Xaml.Input.FocusManager.GetFocusedElement(shown) is TextBox { Tag: string place }
        && (accounts.Entries.Any(entry => AccountsView.NamePlace(entry.Account) == place) || logins.Lines.Values.Any(line => LoginLineView.CodePlace(line) == place));

    private TerminalUse UseOf(AccountEntry entry) => accounts.Switching == entry.Account.Id ? TerminalUse.Switching
        : entry.Account.Logins.Any(login => login.Kind == LoginKind.Default) ? TerminalUse.Current
        : entry.Exchange is not null ? TerminalUse.Available : TerminalUse.None;

    private AccountsActions Actions => new(
        async account =>
        {
            // 숨긴 계정을 고르면 다시 보인다.
            if (accounts.Entries.Any(entry => entry.Account.Id == account.Id && !entry.IsShown)) await accounts.Show(account, true);
            await monitor.SelectForBar(account);
        },
        account => _ = actions.UseInTerminal(account), (account, isShown) => _ = accounts.Show(account, isShown), (account, name) => _ = accounts.Rename(account, name),
        (id, place) => _ = accounts.Move(id, place), account => _ = actions.Remove(account), actions.Fix, service => actions.SignIn(service), logins);

    internal async Task<string?> ChooseFolder(string variable)
    {
        var picker = new FolderPicker(window.AppWindow.Id) { CommitButtonText = Say($"{variable} 폴더로 추가", $"Add as {variable} folder") };
        return (await picker.PickSingleFolderAsync())?.Path;
    }

    /// <summary>한 창에 물음을 둘 띄울 수 없다. 답하기 전에 창을 닫으면 하지 말라는 뜻으로 본다.</summary>
    internal async Task<Consent> Ask(Confirmation confirmation)
    {
        if (isBusy) return Consent.Busy;
        isBusy = true;
        try
        {
            // 창이 뜨기 전에는 물음을 띄울 수 없다.
            while (!root.IsLoaded && !closing.Task.IsCompleted) await Task.Delay(50);
            if (closing.Task.IsCompleted) return Consent.Refused;
            var answer = new ContentDialog
            {
                Title = confirmation.Title, PrimaryButtonText = confirmation.Action ?? "", CloseButtonText = confirmation.Action is null ? Say("확인", "OK") : Say("취소", "Cancel"),
                Content = new TextBlock { Text = confirmation.Message, TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true },
                DefaultButton = confirmation.Action is null || confirmation.IsDestructive ? ContentDialogButton.Close : ContentDialogButton.Primary,
                XamlRoot = root.XamlRoot, RequestedTheme = root.RequestedTheme,
            }.ShowAsync().AsTask();
            return await Task.WhenAny(answer, closing.Task) == answer && await answer == ContentDialogResult.Primary ? Consent.Given : Consent.Refused;
        }
        finally
        {
            isBusy = false;
            DrawAccounts();
        }
    }

    private SystemState SystemState()
    {
        var version = Assembly.GetExecutingAssembly().GetName().Version!.ToString(3);
        return new(StartupEntry.IsOn, SetOpensAtLogin, StartupEntry.Note, areAlertsDenied(), version, () => _ = actions.Reset(), updates is null ? null : CheckForUpdates, log?.Remaining, SetDetailedLog, SaveLog);
    }

    private void SetOpensAtLogin(bool isOn)
    {
        StartupEntry.IsOn = isOn;
        // 윈도우에서 꺼 두었으면 앱이 켤 수 없다. 스위치를 되돌리고 까닭을 보인다.
        if (StartupEntry.IsOn != isOn) Draw(isNewPage: true);
    }

    internal async void CheckForUpdates()
    {
        var message = await updates!.Check() switch
        {
            true when await updates.Install() => null,
            true => new Confirmation(Say("업데이트를 설치하지 못했습니다", "Couldn't install the update"), Say("인터넷 연결을 확인하고 다시 해 보세요.", "Check your internet connection and try again.")),
            false when updates.InstallsItself => new Confirmation(Say("최신 버전입니다", "You're up to date"), Say("새 버전이 나오면 화면이 닫혀 있을 때 자동으로 바뀝니다.", "New versions install automatically while the app's windows are closed.")),
            false => new Confirmation(Say("최신 버전입니다", "You're up to date"), Say("새 버전이 나오면 「업데이트 확인」을 눌러 설치할 수 있습니다.", "When a new version is out, click Check for Updates to install it.")),
            null => new Confirmation(Say("새 버전을 확인하지 못했습니다", "Couldn't check for updates"), Say("인터넷 연결을 확인하고 다시 해 보세요.", "Check your internet connection and try again.")),
        };
        if (message is not null) await Ask(message);
    }
}
