#if DEBUG
using System.Runtime.InteropServices;
using System.Text.Json;
using Microsoft.UI.Xaml;
using Windows.Graphics;

namespace AgentUsage;

/// <summary>
/// 실제 화면에서만 볼 수 있는 것을 확인하는 개발용 기능. <c>AGENTUSAGE_DEMO</c> 폴더에 가짜 로그인을 만들고, 앱을 실제로 켜서
/// 창을 차례로 연 뒤 이 앱의 창이 있는 자리만 그림으로 저장하고 끝난다. 사용자의 로그인과 설정은 읽지 않고 입력도 만들지 않는다.
/// </summary>
internal sealed partial class Demo(string folder) : IUsageHost
{
    internal static string? Folder => Environment.GetEnvironmentVariable("AGENTUSAGE_DEMO");

    internal AppPaths Paths { get; } = new(Path.Combine(folder, "home"), Path.Combine(folder, "data"));

    internal void Prepare()
    {
        foreach (var (name, isDefault) in new[] { ("me", true), ("team", false) })
        {
            var login = Path.Combine(Paths.Home, isDefault ? ".claude" : ".claude-" + name);
            Write(Path.Combine(login, ".credentials.json"), new { claudeAiOauth = new { accessToken = name, expiresAt = DateTimeOffset.UtcNow.AddHours(5).ToUnixTimeMilliseconds() } });
            Write(isDefault ? Path.Combine(Paths.Home, ".claude.json") : Path.Combine(login, ".claude.json"),
                new { oauthAccount = new { accountUuid = name, organizationUuid = "org-" + name, emailAddress = name + "@example.com" } });
        }
    }

    private static void Write(string file, object content)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(file)!);
        File.WriteAllText(file, JsonSerializer.Serialize(content));
    }

    internal async Task Run(AppShell shell)
    {
        await Task.Delay(1500);
        Note(shell);
        Save("welcome", shell.Shown("popover"));
        shell.Do("close");
        await Task.Delay(400);
        await Step(shell, "summary");
        await Step(shell, "popover");
        await Step(shell, "settings");
        await Step(shell, "login");
        shell.Do("web");
        await Task.Delay(5000);
        Save("web", shell.Shown("web"));
        shell.Do("web-close");
        shell.Do("detach");
        await Step(shell, "clear");
        await Step(shell, "opacity");
        await Step(shell, "less");
        shell.Do("close");
        await Task.Delay(400);
        Save("closed", shell.Shown("popover"));
        shell.Do("flash");
        for (var turn = 0; turn < 8; turn++)
        {
            await Task.Delay(250);
            Note(shell);
        }
        Save("bar", shell.Shown("bar"));
        await Step(shell, "summary");
    }

    private void Note(AppShell shell) => File.AppendAllText(
        Path.Combine(folder, "places.txt"),
        string.Join(", ", new[] { "taskbar", "tray", "bar", "popover" }.Select(name => shell.Shown(name) is { } at ? $"{name} {at.X} {at.Y} {at.Width} {at.Height}" : name + " 없음")) + "\n");

    private async Task Step(AppShell shell, string name)
    {
        shell.Do(name);
        await Task.Delay(900);
        Save(name, shell.Shown(name));
    }

    // 가짜 서버와 CLI

    public Task<IReadOnlyList<Account>> Accounts() => Task.FromResult<IReadOnlyList<Account>>([]);

    public Task<HttpAnswer?> Http(HttpQuery query)
    {
        var isTeam = query.Headers.Any(header => header.Any(text => text.Contains("team")));
        var name = isTeam ? "team" : "me";
        var now = DateTimeOffset.UtcNow;
        var body = !query.Url.Contains("anthropic", StringComparison.Ordinal) ? "{}" : query.Url.EndsWith("profile", StringComparison.Ordinal)
            ? JsonSerializer.Serialize(new { account = new { uuid = name, email = name + "@example.com" }, organization = new { uuid = "org-" + name, name } })
            : JsonSerializer.Serialize(new
            {
                five_hour = new { utilization = isTeam ? 86 : 32, resets_at = now.AddHours(isTeam ? 0.8 : 2.4) },
                seven_day = new { utilization = isTeam ? 41 : 57, resets_at = now.AddDays(isTeam ? 2 : 4) },
            });
        return Task.FromResult<HttpAnswer?>(new HttpAnswer(200, null, body));
    }

    public Task<AccessToken> ClaudeToken(Login login) => Task.FromResult(new AccessToken(login.Reference.Contains("team") ? "team" : "me", false, "1"));
    public Task RefreshClaudeLogin(Login login) => throw new ProblemException(Problem.Unavailable);
    public Task<string> ClaudeSession(Login login) => throw new ProblemException(Problem.Unavailable);
    public Task<string?> ClaudeVersion() => Task.FromResult<string?>(null);
    public Task<CliProgram> CodexCommand() => throw new ProblemException(Problem.ExecutableNotFound);
    public Task<CliProgram> SignInProgram(Service service) => throw new ProblemException(Problem.Unavailable);
    public Task OpenApp() => Task.CompletedTask;
    public Task<string> AntigravityInstallation() => throw new ProblemException(Problem.ExecutableNotFound);
    public Task<string> RunAntigravity(IReadOnlyList<string> arguments, TimeSpan timeout, string? stopsAt) => throw new ProblemException(Problem.Unavailable);
    public Task<string?> SwitchRecord() => new WindowsHost(Paths).SwitchRecord();
    public Task SaveSwitchRecord(string? text) => new WindowsHost(Paths).SaveSwitchRecord(text);
    public Task<ClaudePlace> ClaudePlace(Login login) => new WindowsHost(Paths).ClaudePlace(login);
    public Task<RunningPrograms> CodexPrograms() => Task.FromResult(new RunningPrograms([], []));
    public Task<bool> EndCodexPrograms(IReadOnlyList<string> ids) => Task.FromResult(false);

    // 화면에서 이 앱의 창이 있는 자리만 저장한다.

    private void Save(string name, RectInt32? place)
    {
        // 자리를 잘못 잡은 창을 찍으면 사용자의 화면이 담긴다.
        if (place is not { Width: > 0 and < 1_600 } area || name == "bar" && (area.Height > 200 || area.X < -10_000))
        {
            File.WriteAllText(Path.Combine(folder, name + ".txt"), $"담지 않음 {place?.X} {place?.Y} {place?.Width} {place?.Height}");
            return;
        }
        var screen = GetDC(0);
        var memory = CreateCompatibleDC(screen);
        var header = new BitmapHeader { Size = 40, Width = area.Width, Height = -area.Height, Planes = 1, Bits = 32 };
        var bitmap = CreateDIBSection(memory, ref header, 0, out var pixels, 0, 0);
        var previous = SelectObject(memory, bitmap);
        // 투명한 창까지 담는다(SRCCOPY | CAPTUREBLT).
        BitBlt(memory, 0, 0, area.Width, area.Height, screen, area.X, area.Y, 0x40CC0020);
        var bytes = new byte[area.Width * area.Height * 4];
        Marshal.Copy(pixels, bytes, 0, bytes.Length);
        SelectObject(memory, previous);
        DeleteObject(bitmap);
        DeleteDC(memory);
        _ = ReleaseDC(0, screen);
        using var file = new BinaryWriter(File.Create(Path.Combine(folder, name + ".bmp")));
        file.Write((ushort)0x4D42);
        file.Write(54 + bytes.Length);
        file.Write(0);
        file.Write(54);
        file.Write(MemoryMarshal.AsBytes(new ReadOnlySpan<BitmapHeader>(in header)));
        file.Write(bytes);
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
    [LibraryImport("gdi32.dll")] private static partial nint CreateCompatibleDC(nint context);
    [LibraryImport("gdi32.dll")] private static partial nint CreateDIBSection(nint context, ref BitmapHeader header, uint usage, out nint pixels, nint section, uint offset);
    [LibraryImport("gdi32.dll")] private static partial nint SelectObject(nint context, nint thing);
    [LibraryImport("gdi32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static partial bool BitBlt(nint target, int x, int y, int width, int height, nint source, int fromX, int fromY, uint how);
    [LibraryImport("gdi32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static partial bool DeleteObject(nint thing);
    [LibraryImport("gdi32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static partial bool DeleteDC(nint context);
}
#endif
