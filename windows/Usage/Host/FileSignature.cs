using System.Runtime.InteropServices;

namespace AgentUsage;

/// <summary>윈도우가 믿는 인증서로 서명됐고 서명한 뒤 바뀌지 않은 파일인지 본다.</summary>
internal static unsafe partial class FileSignature
{
    private static readonly Guid VerifyFile = new("00AAC56B-CD44-11d0-8CC2-00C04FC295EE");

    internal static bool IsValid(string file)
    {
        fixed (char* path = file)
        {
            var target = new FileInfo { Size = (uint)sizeof(FileInfo), Path = path };
            var request = new TrustData
            {
                Size = (uint)sizeof(TrustData),
                Interface = 2, // WTD_UI_NONE
                Union = 1, // WTD_CHOICE_FILE
                File = &target,
                Flags = 0x1000, // WTD_CACHE_ONLY_URL_RETRIEVAL
            };
            var action = VerifyFile;
            return WinVerifyTrust(-1, &action, &request) == 0;
        }
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct FileInfo
    {
        public uint Size;
        public char* Path;
        public nint Handle;
        public nint KnownSubject;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct TrustData
    {
        public uint Size;
        public nint PolicyCallback;
        public nint SipClient;
        public uint Interface;
        public uint Revocation;
        public uint Union;
        public FileInfo* File;
        public uint StateAction;
        public nint StateData;
        public nint Reserved;
        public uint Flags;
        public uint Context;
        public nint SignatureSettings;
    }

    [LibraryImport("wintrust")]
    private static partial int WinVerifyTrust(nint window, Guid* action, TrustData* data);
}
