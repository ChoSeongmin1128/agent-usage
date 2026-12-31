using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;

namespace AgentUsage;

/// <summary>서비스 아이콘. 그릴 때마다 파일을 읽으면 글자보다 늦게 나오므로, 앱을 켤 때 크기마다 읽어 두고 함께 쓴다.</summary>
internal static class Logos
{
    private static readonly Dictionary<(string Name, int Size), BitmapImage> Known = [];

    /// <summary>화면을 그리기 전에 부른다.</summary>
    internal static async Task Load()
    {
        foreach (var name in new[] { Name(Service.Claude, false), Name(Service.Codex, false), Name(Service.Codex, true), Name(Service.Antigravity, false) })
        {
            var file = await File.ReadAllBytesAsync(Path.Combine(AppContext.BaseDirectory, "Assets", name + ".png"));
            foreach (var size in new[] { 12, 14, 16, 18 })
            {
                var logo = new BitmapImage { DecodePixelType = DecodePixelType.Logical, DecodePixelWidth = size };
                await logo.SetSourceAsync(new MemoryStream(file).AsRandomAccessStream());
                Known[(name, size)] = logo;
            }
        }
    }

    internal static ImageSource Of(Service service, bool isDark, int size) => Known[(Name(service, isDark), size)];

    private static string Name(Service service, bool isDark) => service == Service.Codex && isDark ? "codex-dark" : service.Key();
}
