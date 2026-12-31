using Microsoft.UI.Xaml;

namespace AgentUsage;

public sealed partial class App : Application
{
    private AppShell? shell;
    private bool isQuitting;

    public App()
    {
        InitializeComponent();
        // 파일이 잠긴 것 같은 일로 앱이 사라지지 않게 한다. 하던 일만 멈추고 까닭을 남긴다.
        UnhandledException += (_, problem) =>
        {
            problem.Handled = true;
            Directory.CreateDirectory(AppPaths.Current.Data);
            shell?.Note(Say($"예상하지 못한 오류: {problem.Exception.GetType().Name} {problem.Exception.TargetSite?.Name}", $"unexpected error: {problem.Exception.GetType().Name} {problem.Exception.TargetSite?.Name}"));
            File.WriteAllText(AppPaths.Current.ErrorReport, $"{DateTimeOffset.Now}\n{problem.Exception}");
        };
    }

    /// <summary>앱을 다시 실행하면 이미 켜진 앱의 설정을 연다. 작업 표시줄에 자리가 없어도 들어갈 수 있다.</summary>
    internal void Reopen() => shell?.ShowSettings();

    protected override async void OnLaunched(LaunchActivatedEventArgs args)
    {
        // 창을 모두 닫아도 트레이에 남는다.
        DispatcherShutdownMode = DispatcherShutdownMode.OnExplicitShutdown;
        await Logos.Load();
#if DEBUG
        if (Captures.Folder is { } folder)
        {
            await new Captures(folder).Run();
            Exit();
            return;
        }
        if (PanelTimings.Folder is { } timings)
        {
            await new PanelTimings(timings).Run();
            Exit();
            return;
        }
        if (Demo.Folder is { } demoFolder)
        {
            var demo = new Demo(demoFolder);
            demo.Prepare();
            AppDomain.CurrentDomain.FirstChanceException += (_, problem) => File.AppendAllText(Path.Combine(demoFolder, "error.txt"), problem.Exception + "\n\n");
            shell = new AppShell(demo.Paths, demo);
            await shell.Start();
            await demo.Run(shell);
            Quit();
            return;
        }
#endif
        shell = new AppShell(AppPaths.Current, new WindowsHost(AppPaths.Current));
        await shell.Start();
    }

    /// <summary>아이콘과 작업 표시줄 표시를 거두고 끝낸다. 하던 일을 멈추다가 잘못돼도 아이콘 없는 앱이 남지 않게 끝은 낸다.</summary>
    /// <param name="last">파일을 쓰던 일이 모두 멈춘 뒤 끝내기 바로 전에 할 일</param>
    internal async void Quit(Func<Task>? last = null)
    {
        if (isQuitting) return;
        isQuitting = true;
        try
        {
            if (shell is not null) await shell.Stop();
            shell?.Dispose();
            if (last is not null) await last();
        }
        finally
        {
            Exit();
        }
    }
}
