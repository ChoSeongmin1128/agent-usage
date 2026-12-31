using System.Runtime.InteropServices;

namespace AgentUsage;

/// <summary>Microsoft Store에서 받은 앱인지. 폴더에 놓고 쓰는 시험판에는 패키지가 없다.</summary>
public static partial class AppPackage
{
    private const int NoPackage = 15_700;

    public static readonly bool IsPresent = Find();

    /// <summary>앱을 켤 때 쓰는 이름</summary>
    public static string? FamilyName => IsPresent ? Windows.ApplicationModel.Package.Current.Id.FamilyName : null;

    private static bool Find()
    {
        uint length = 0;
        return GetCurrentPackageFullName(ref length, 0) != NoPackage;
    }

    [LibraryImport("kernel32")]
    private static partial int GetCurrentPackageFullName(ref uint length, nint name);
}
