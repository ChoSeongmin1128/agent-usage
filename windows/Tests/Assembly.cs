using System.Runtime.CompilerServices;

[assembly: Parallelize(Scope = ExecutionScope.MethodLevel)]

namespace AgentUsage.Tests;

[TestClass]
public static class AssemblyHooks
{
    /// <summary>글을 견주는 시험은 한국어로 한다.</summary>
    [ModuleInitializer]
    internal static void ChooseLanguage() => Environment.SetEnvironmentVariable("AGENTUSAGE_LANGUAGE", "ko");

    [AssemblyCleanup]
    public static void CleanUp() => FakeHome.DisposeAll();
}
