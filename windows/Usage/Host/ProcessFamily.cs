using System.Diagnostics;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

namespace AgentUsage;

/// <summary>담긴 프로세스와 그 자식을 앱이 끝날 때 함께 끝낸다. 앱이 갑자기 종료돼도 운영체제가 끝낸다.</summary>
internal sealed partial class ProcessFamily : IDisposable
{
    private const int ExtendedLimits = 9;
    private const uint KillOnClose = 0x2000;

    private readonly SafeFileHandle job = CreateJobObjectW(0, 0);

    internal ProcessFamily()
    {
        var limits = new Limits { Flags = KillOnClose };
        SetInformationJobObject(job, ExtendedLimits, limits, (uint)Marshal.SizeOf<Limits>());
    }

    internal void Add(Process process) => AssignProcessToJobObject(job, process.SafeHandle);

    public void Dispose() => job.Dispose();

    /// <summary>JOBOBJECT_EXTENDED_LIMIT_INFORMATION(64비트)</summary>
    [StructLayout(LayoutKind.Explicit, Size = 144)]
    private struct Limits
    {
        [FieldOffset(16)]
        public uint Flags;
    }

    [LibraryImport("kernel32")]
    private static partial SafeFileHandle CreateJobObjectW(nint security, nint name);

    [LibraryImport("kernel32")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool SetInformationJobObject(SafeFileHandle job, int kind, in Limits limits, uint size);

    [LibraryImport("kernel32")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool AssignProcessToJobObject(SafeFileHandle job, SafeProcessHandle process);
}
