using Microsoft.UI.Dispatching;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.Web.WebView2.Core;
using static AgentUsage.Layout;

namespace AgentUsage;

/// <summary>
/// 앱 안에서 claude.ai에 로그인하고 세션 키를 넘긴다. 브라우저의 로그인과 섞이지 않게 기록을 남기지 않는 창을 쓴다.
/// </summary>
internal sealed class WebLoginWindow
{
    private const string Site = "https://claude.ai";
    private readonly Window window;
    private readonly WebView2 web = new();
    private readonly InfoBar notice = new() { IsClosable = false, Severity = InfoBarSeverity.Warning };
    private readonly ProgressBar progress = new() { IsIndeterminate = true };
    private readonly Button retry = new() { Content = Say("다시 로그인", "Sign In Again") };
    private readonly DispatcherQueueTimer watching;
    private readonly string folder;
    private readonly Func<string, CancellationToken, Task> connect;
    private readonly CancellationTokenSource closing = new();
    /// <summary>확인하고 있거나 거절된 키. 같은 키를 되풀이해 묻지 않는다.</summary>
    private string? tried;
    private bool isClosed;

    /// <param name="folder">WebView2가 쓰는 폴더</param>
    /// <param name="account">다시 로그인하는 계정의 식별자. 새 계정이면 null이다.</param>
    /// <param name="connect">세션 키를 확인하고 저장한다. 하지 못하면 <see cref="LoginException"/>을 던진다. 창을 닫으면 저장하지 않게 취소한다.</param>
    internal WebLoginWindow(string folder, string? account, Func<string, CancellationToken, Task> connect)
    {
        (this.folder, Account, this.connect) = (folder, account, connect);
        window = new Window { Title = Say("Claude 웹 로그인", "Claude Web Login"), Content = Root() };
        window.AppWindow.TitleBar.PreferredTheme = TitleBarTheme.UseDefaultAppMode;
        window.AppWindow.SetIcon(Path.Combine(AppContext.BaseDirectory, "Assets", "app.ico"));
        var scale = Windows.Win32.PInvoke.GetDpiForWindow((Windows.Win32.Foundation.HWND)WinRT.Interop.WindowNative.GetWindowHandle(window)) / 96.0;
        window.AppWindow.Resize(new((int)(520 * scale), (int)(760 * scale)));
        watching = window.DispatcherQueue.CreateTimer();
        watching.Interval = TimeSpan.FromSeconds(1);
        watching.Tick += async (_, _) => await LookForKey();
        retry.Click += (_, _) => StartOver();
        window.Closed += (_, _) =>
        {
            isClosed = true;
            closing.Cancel();
            watching.Stop();
            web.Close();
            Closed?.Invoke();
        };
    }

    internal event Action? Closed;

    internal string? Account { get; }

#if DEBUG
    internal Windows.Graphics.RectInt32 Bounds => new(window.AppWindow.Position.X + 12, window.AppWindow.Position.Y, window.AppWindow.Size.Width - 24, window.AppWindow.Size.Height - 12);
#endif

    internal void Close() => window.Close();

    /// <param name="asksForKey">로그인 화면 대신 세션 키를 넣는 칸부터 보인다.</param>
    internal async void Open(bool asksForKey = false)
    {
        window.Activate();
        if (asksForKey)
        {
            while (window.Content is FrameworkElement { IsLoaded: false }) await Task.Delay(50);
            await AskForKey();
        }
        if (isClosed || web.CoreWebView2 is not null) return;
        try
        {
            var environment = await CoreWebView2Environment.CreateWithOptionsAsync(null, folder, new());
            var options = environment.CreateCoreWebView2ControllerOptions();
            options.IsInPrivateModeEnabled = true;
            await web.EnsureCoreWebView2Async(environment, options);
        }
        catch (Exception) when (!isClosed)
        {
            Tell(Say("로그인 화면을 열지 못했습니다", "Couldn't open the sign-in page"), Say("Windows의 WebView2가 필요합니다. 아래에서 세션 키를 직접 넣을 수 있습니다.", "Windows WebView2 is required. You can enter a session key below instead."));
            return;
        }
        if (isClosed || web.CoreWebView2 is not { } browser) return;
        browser.Navigate(Site + "/login");
        watching.Start();
    }

    private Grid Root()
    {
        notice.ActionButton = retry;
        var byHand = new Button { Content = Say("세션 키 입력", "Enter Session Key") };
        byHand.Click += async (_, _) => await AskForKey();
        var cancel = new Button { Content = Say("취소", "Cancel") };
        cancel.Click += (_, _) => window.Close();
        progress.Visibility = Visibility.Collapsed;
        var root = new Grid { RequestedTheme = new Look(Taskbar.AreAppsDark).Theme };
        FrameworkElement[] parts = [notice, web, progress, Layout.Columns(8, (0, byHand), (null, null), (0, cancel)).With(line => line.Margin = new Thickness(12))];
        for (var index = 0; index < parts.Length; index++)
        {
            root.RowDefinitions.Add(new RowDefinition { Height = parts[index] == web ? new GridLength(1, GridUnitType.Star) : GridLength.Auto });
            Grid.SetRow(parts[index], index);
            root.Children.Add(parts[index]);
        }
        return root;
    }

    /// <summary>로그인하면 생기는 쿠키를 기다린다. 화면의 내용은 읽지 않는다.</summary>
    private async Task LookForKey()
    {
        if (isClosed || web.CoreWebView2 is null) return;
        var cookies = await web.CoreWebView2.CookieManager.GetCookiesAsync(Site);
        if (cookies.FirstOrDefault(cookie => cookie.Name == "sessionKey")?.Value is { Length: > 0 } key) await Try(key);
    }

    private async Task Try(string key)
    {
        if (isClosed || key == tried) return;
        tried = key;
        notice.IsOpen = false;
        progress.Visibility = Visibility.Visible;
        try
        {
            await connect(key, closing.Token);
            if (!isClosed) window.Close();
        }
        catch (Exception problem) when (isClosed || problem is LoginException or IOException or UnauthorizedAccessException)
        {
            // 닫은 뒤에 온 답은 버린다.
            if (isClosed) return;
            Tell(Say("연결하지 못했습니다", "Couldn't connect"), problem is LoginException ? problem.Message : Say("로그인을 저장하지 못했습니다. 다시 로그인하세요.", "Couldn't save the login. Sign in again."));
        }
        finally
        {
            progress.Visibility = Visibility.Collapsed;
        }
    }

    private void Tell(string title, string message)
    {
        (notice.Title, notice.Message, notice.IsOpen) = (title, message, true);
        retry.Visibility = web.CoreWebView2 is null ? Visibility.Collapsed : Visibility.Visible;
    }

    private void StartOver()
    {
        notice.IsOpen = false;
        tried = null;
        web.CoreWebView2.CookieManager.DeleteAllCookies();
        web.CoreWebView2.Navigate(Site + "/login");
    }

    private async Task AskForKey()
    {
        var box = new PasswordBox { Header = Say("claude.ai의 sessionKey 쿠키 값", "The sessionKey cookie value from claude.ai") };
        var dialog = new ContentDialog
        {
            Title = Say("세션 키 입력", "Enter Session Key"), Content = box, PrimaryButtonText = Say("연결", "Connect"), CloseButtonText = Say("취소", "Cancel"), DefaultButton = ContentDialogButton.Primary,
            XamlRoot = window.Content.XamlRoot, RequestedTheme = ((FrameworkElement)window.Content).RequestedTheme,
        };
        // WebView2는 창 위에 뜬 물음도 가린다.
        web.Visibility = Visibility.Collapsed;
        var answer = await dialog.ShowAsync();
        if (isClosed) return;
        web.Visibility = Visibility.Visible;
        if (answer != ContentDialogResult.Primary || WebLogins.Normalize(box.Password) is not { Length: > 0 } key) return;
        tried = null;
        await Try(key);
    }
}
