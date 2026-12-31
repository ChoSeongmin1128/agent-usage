#if DEBUG
using System.Diagnostics;
using System.Runtime.InteropServices;
using Windows.Win32;
using Windows.Win32.Foundation;

namespace AgentUsage;

/// <summary>
/// 창이 보인 뒤 내용이 다 나오기까지 걸린 시간을 재는 개발용 기능. 가짜 로그인으로 앱을 켜고 팝오버와 요약을 여닫아
/// <c>AGENTUSAGE_TIMINGS</c> 폴더에 적고 끝난다. 창은 모두 화면 밖에 두고 초점과 트레이를 쓰지 않아 사용자는 모른다.
/// <c>AGENTUSAGE_TIMINGS_SCREEN</c>을 주면 실제 자리에서 초점까지 가져가며 잰다. 사용자가 돌아오면 그만둔다.
/// </summary>
internal sealed partial class PanelTimings(string folder)
{
    internal static string? Folder => Environment.GetEnvironmentVariable("AGENTUSAGE_TIMINGS");
    internal static bool IsOffScreen => Folder is not null && !IsOnScreen;
    private static bool IsOnScreen => Environment.GetEnvironmentVariable("AGENTUSAGE_TIMINGS_SCREEN") is not null;

    internal async Task Run()
    {
        Directory.CreateDirectory(folder);
        var lines = new List<string>();
        try
        {
            await MeasureShell(lines);
        }
        catch (Exception problem)
        {
            lines.Add(problem.ToString());
        }
        await File.WriteAllLinesAsync(Path.Combine(folder, "timings.txt"), lines);
    }

    private async Task MeasureShell(List<string> lines)
    {
        var demo = new Demo(folder);
        demo.Prepare();
        var shell = new AppShell(demo.Paths, demo);
        await shell.Start();
        await Task.Delay(1500);
        shell.Do("popover-close");
        foreach (var (step, window) in new[] { ("popover", shell.PopoverWindow), ("summary", shell.SummaryWindow) })
        {
            foreach (var closed in new[] { 1000, 320, 500, 350, 800, 320, 2500, 330, 600, 320 })
            {
                await Task.Delay(closed);
                if (IsOnScreen && IsUserBack) break;
                using var watch = new Watch(window);
                shell.Do(step);
                await Task.Delay(700);
                lines.Add($"{step} 닫힌 {closed}ms: {watch.Finish()}");
                shell.Do(step + "-close");
            }
        }
        // 떼어 낸 창을 닫으면 다시 작업 표시줄 위에서 열리는지 본다.
        foreach (var step in new[] { "summary", "summary-close", "popover", "popover-close", "detach", "detached-close", "popover" })
        {
            shell.Do(step);
            await Task.Delay(700);
            if (shell.Shown(step == "summary" ? step : "popover") is { } place) lines.Add($"{step} 아래 끝 {place.Y + place.Height}, 작업 표시줄 {shell.Shown("taskbar")?.Y}, 높이 {shell.Shown("taskbar")?.Height}");
        }
        await shell.Stop();
        shell.Dispose();
    }

    private static bool IsUserBack
    {
        get
        {
            var last = new LastInput { Size = 8 };
            GetLastInputInfo(ref last);
            return Environment.TickCount - last.Time < 60_000;
        }
    }

    private struct LastInput
    {
        public int Size, Time;
    }

    [LibraryImport("user32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static partial bool GetLastInputInfo(ref LastInput last);

    /// <summary>다른 스레드에서 창의 모습을 계속 읽는다.</summary>
    private sealed class Watch : IDisposable
    {
        private readonly CancellationTokenSource stopping = new();
        private readonly Task reading;
        private readonly List<(double At, long Look, bool IsBlank)> frames = [];
        private readonly List<(double At, int Y)> places = [];

        internal Watch(HWND window) => reading = Task.Factory.StartNew(() => Read(window), TaskCreationOptions.LongRunning);

        private void Read(HWND window)
        {
            var clock = Stopwatch.StartNew();
            while (!stopping.IsCancellationRequested)
            {
                if (!PInvoke.IsWindowVisible(window) || IsCloaked(window) || !PInvoke.GetWindowRect(window, out var place) || place.Width < 10 || place.X < -25_000)
                {
                    Thread.Sleep(1);
                    continue;
                }
                var at = clock.Elapsed.TotalMilliseconds;
                if (places.Count == 0 || places[^1].Y != place.Y) places.Add((at, place.Y));
                var (look, isBlank) = See(window, place.Width, place.Height);
                if (frames.Count == 0 || frames[^1].Look != look) frames.Add((at, look, isBlank));
            }
        }

        internal string Finish()
        {
            stopping.Cancel();
            reading.Wait();
            if (frames.Count == 0) return "보이지 않음";
            var shown = frames[0].At;
            var filled = frames.FirstOrDefault(frame => !frame.IsBlank);
            return $"연 뒤 {shown:0}ms에 보임, 내용 {(filled == default ? "없음" : $"{filled.At - shown:0}ms")}, 다 나옴 {frames[^1].At - shown:0}ms, 모습 {frames.Count}번, 움직임 {places[^1].At - places[0].At:0}ms 동안 {places.Count}번 {places[0].Y - places[^1].Y}픽셀";
        }

        public void Dispose() => stopping.Cancel();
    }

    private static unsafe bool IsCloaked(HWND window)
    {
        int cloaked;
        return PInvoke.DwmGetWindowAttribute(window, Windows.Win32.Graphics.Dwm.DWMWINDOWATTRIBUTE.DWMWA_CLOAKED, &cloaked, sizeof(int)).Succeeded && cloaked != 0;
    }

    /// <returns>같은 모습이면 같은 수와, 글이나 그림 없이 한 색인지</returns>
    private static (long Look, bool IsBlank) See(HWND window, int width, int height)
    {
        var screen = GetDC(0);
        var memory = CreateCompatibleDC(screen);
        var header = new BitmapHeader { Size = 40, Width = width, Height = -height, Planes = 1, Bits = 32 };
        var bitmap = CreateDIBSection(memory, ref header, 0, out var pixels, 0, 0);
        var previous = SelectObject(memory, bitmap);
        // 보이는 그대로(PW_RENDERFULLCONTENT)
        PrintWindow(window, memory, 2);
        var colors = new int[width * height];
        Marshal.Copy(pixels, colors, 0, colors.Length);
        SelectObject(memory, previous);
        DeleteObject(bitmap);
        DeleteDC(memory);
        _ = ReleaseDC(0, screen);
        var look = 17L;
        foreach (var color in colors) look = look * 31 + color;
        // 테두리를 뺀 가운데
        var first = colors[height / 2 * width + 20];
        var isBlank = Enumerable.Range(10, height - 20).All(y => Enumerable.Range(10, width - 20).All(x => colors[y * width + x] == first));
        return (look, isBlank);
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct BitmapHeader
    {
        public int Size, Width, Height;
        public short Planes, Bits;
        public int Compression, ImageSize, HorizontalResolution, VerticalResolution, Colors, ImportantColors;
    }

    [LibraryImport("user32.dll")] private static partial nint GetDC(nint window);
    [LibraryImport("user32.dll")] private static partial int ReleaseDC(nint window, nint context);
    [LibraryImport("user32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static partial bool PrintWindow(nint window, nint context, uint how);
    [LibraryImport("gdi32.dll")] private static partial nint CreateCompatibleDC(nint context);
    [LibraryImport("gdi32.dll")] private static partial nint CreateDIBSection(nint context, ref BitmapHeader header, uint usage, out nint pixels, nint section, uint offset);
    [LibraryImport("gdi32.dll")] private static partial nint SelectObject(nint context, nint thing);
    [LibraryImport("gdi32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static partial bool DeleteObject(nint thing);
    [LibraryImport("gdi32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static partial bool DeleteDC(nint context);
}
#endif
