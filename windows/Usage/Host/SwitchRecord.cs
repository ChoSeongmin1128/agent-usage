using System.Security.Cryptography;
using System.Text;

namespace AgentUsage;

/// <summary>끝나지 않은 기본 로그인 전환의 기록. 토큰이 들어 있어 이 PC의 이 사용자만 풀 수 있게 잠근다.</summary>
internal sealed class SwitchRecord(string file)
{
    /// <summary>없으면 null이다. 있는데 읽지 못하면 예외를 던진다. 되돌릴 로그인을 없는 것으로 보면 안 된다.</summary>
    internal string? Read()
    {
        try
        {
            return Encoding.UTF8.GetString(ProtectedData.Unprotect(File.ReadAllBytes(file), null, DataProtectionScope.CurrentUser));
        }
        catch (Exception exception) when (exception is FileNotFoundException or DirectoryNotFoundException)
        {
            return null;
        }
    }

    internal void Write(string? text)
    {
        if (text is null)
        {
            File.Delete(file);
            return;
        }
        AtomicFile.Write(file, ProtectedData.Protect(Encoding.UTF8.GetBytes(text), null, DataProtectionScope.CurrentUser));
        if (Read() != text) throw new IOException(Say("전환 기록을 다시 읽은 값이 다름", "the switch record didn't match when read back"));
    }
}
