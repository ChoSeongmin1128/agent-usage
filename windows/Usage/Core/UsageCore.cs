using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using System.Text.Json;
using System.Text.Json.Serialization.Metadata;

namespace AgentUsage;

/// <summary>맥과 윈도우가 함께 쓰는 Rust 조회 코드</summary>
public sealed class UsageCore(string directory, IUsageHost host)
{
    public string Directory => directory;

    /// <summary>여러 계정을 한꺼번에 불러도 된다. 묻고 있는 계정을 다시 물으면 앞선 조회를 기다렸다가 그 결과로 모자랄 때만 묻는다.</summary>
    public Task<Answer?> Ask(Account account, Access access) =>
        Wait(new Call(CallKind.Ask) { Account = account, Access = access }, CoreJson.Default.Answer);

    public async Task<Contents> Contents() =>
        await Wait(new Call(CallKind.Contents), CoreJson.Default.Contents) ?? AgentUsage.Contents.Empty;

    /// <summary>계정마다 자동으로 다시 물을 시각과 앱이 깨어날 시각</summary>
    public async Task<CheckPlan> NextChecks(IReadOnlyList<Account> accounts, Attention attention) =>
        await Wait(new Call(CallKind.NextChecks) { Accounts = accounts, Attention = attention }, CoreJson.Default.CheckPlan) ?? CheckPlan.Empty;

    /// <summary>서비스 회사가 알린 장애. 확인하지 못한 서비스는 없고, 장애가 없으면 null이다.</summary>
    public async Task<IReadOnlyDictionary<string, ServiceIssue?>> ServiceIssues() =>
        await Wait(new Call(CallKind.ServiceIssues), CoreJson.Default.DictionaryStringServiceIssue) ?? [];

    /// <summary>claude.ai 세션 키로 볼 수 있는 조직마다의 주인. 사용량을 볼 가능성이 큰 조직이 먼저다.</summary>
    /// <param name="known">이 로그인을 앞서 확인했을 때의 주인</param>
    public async Task<IReadOnlyList<Owner>> WebOrganizations(string session, Owner? known = null)
    {
        var answer = await Wait(new Call(CallKind.WebOrganizations) { Session = session, Known = known }, CoreJson.Default.WebOrganizationsAnswer);
        if (answer?.Organizations is { Count: > 0 } organizations) return organizations;
        throw new LoginException(answer?.Refusal?.Message ?? Say("로그인한 계정을 확인하지 못했습니다. 잠시 뒤 다시 시도하세요.", "Couldn't verify the account you signed in to. Try again in a moment."));
    }

    public Task<bool> SelectMenuBarAccount(Service service, string id) =>
        Wait(new Call(CallKind.SelectMenuBarAccount) { Service = service, AccountId = id }, CoreJson.Default.Boolean);

    /// <summary>지운 계정의 기록을 버린다.</summary>
    public Task<bool> Forget(string id) =>
        Wait(new Call(CallKind.Forget) { AccountId = id }, CoreJson.Default.Boolean);

    /// <summary>공식 CLI로 로그인한다. 없으면 먼저 설치한다. 토큰은 CLI가 저장하고 앱은 단계만 본다.</summary>
    /// <param name="folder">로그인을 둘 폴더. null이면 CLI의 기본 자리다.</param>
    /// <param name="onStage">단계가 바뀔 때마다 부른 스레드에서 부른다.</param>
    public async Task<SignInOutcome> SignIn(string id, Service service, string? folder, Action<SignInStage> onStage)
    {
        var signingIn = Wait(new Call(CallKind.SignIn) { Id = id, Service = service, Folder = folder }, CoreJson.Default.SignInOutcome);
        ulong number = 0;
        while (!signingIn.IsCompleted)
        {
            if (await Wait(new Call(CallKind.SignInStage) { Id = id, After = number }, CoreJson.Default.NextSignInStage) is not { } next) continue;
            number = next.Number;
            if (!signingIn.IsCompleted) onStage(next.Stage);
        }
        return await signingIn ?? new(SignInOutcomeKind.Failed, Say("로그인을 시작하지 못했습니다.", "Couldn't start signing in."));
    }

    /// <summary>로그인 페이지가 보여 준 코드를 넘긴다.</summary>
    public Task<bool> SendSignInCode(string id, string code) => Wait(new Call(CallKind.SignInCode) { Id = id, Code = code }, CoreJson.Default.Boolean);

    public Task<bool> CancelSignIn(string id) => Wait(new Call(CallKind.CancelSignIn) { Id = id }, CoreJson.Default.Boolean);

    // 로그

    /// <summary>문제를 찾을 때 볼 로그에 남긴다. 메일과 폴더, 키는 Rust가 가린다.</summary>
    /// <param name="isDetailed">자세한 로그를 켰을 때만 남길지</param>
    public Task Log(string topic, string text, bool isDetailed = false) =>
        Wait(new Call(CallKind.Log) { Topic = topic, Text = text, IsDetailed = isDetailed }, CoreJson.Default.Boolean);

    /// <summary>자세한 로그가 꺼질 때까지 남은 시간. 꺼져 있으면 null이다.</summary>
    public Task<DetailedLog?> ReadDetailedLog() => Wait(new Call(CallKind.DetailedLogUntil), CoreJson.Default.DetailedLog);

    /// <summary>0이면 끈다.</summary>
    public Task<bool> SetDetailedLog(bool isOn) => Wait(new Call(CallKind.SetDetailedLog) { IsOn = isOn }, CoreJson.Default.Boolean);

    /// <summary>최근 로그. 오래된 것이 먼저다.</summary>
    public async Task<IReadOnlyList<string>> LogLines(int count) =>
        await Wait(new Call(CallKind.LogLines) { Count = count }, CoreJson.Default.IReadOnlyListString) ?? [];

    // 명령이 맡긴 일

    public string Requests => Path.Combine(directory, "requests");

    /// <summary>아직 받지 않은 일. 한 번만 나온다.</summary>
    public async Task<IReadOnlyList<AppRequest>> TakeRequests() =>
        await Wait(new Call(CallKind.TakeRequests), CoreJson.Default.IReadOnlyListAppRequest) ?? [];

    public Task<bool> Answer(string id, RequestReply reply) =>
        Wait(new Call(CallKind.AnswerRequest) { Id = id, Reply = reply }, CoreJson.Default.Boolean);

    /// <summary>기본 로그인을 전환하기 전에 보여 줄 글</summary>
    /// <param name="name">새로 기본이 될 계정</param>
    public Task<Prompt?> PlanSwitch(Service service, string name) =>
        Wait(new Call(CallKind.PlanSwitch) { Service = service, Name = name }, CoreJson.Default.Prompt);

    /// <summary>두 로그인의 주인을 확인하고 맞바꾼다. 하지 못하면 보여 줄 글을 돌려준다.</summary>
    /// <param name="programs">끝내도 된다고 사용자가 확인한 프로그램</param>
    public async Task<string?> Switch(Exchange exchange, IReadOnlyList<string> programs)
    {
        var answer = await Wait(new Call(CallKind.Switch) { Exchange = exchange, Programs = programs }, CoreJson.Default.SwitchAnswer);
        return answer is null ? Say("터미널 로그인을 바꾸지 못했습니다.", "Couldn't switch the terminal login.") : answer.Problem;
    }

    /// <summary>지난번에 끊긴 전환을 되돌린다.</summary>
    public async Task<Recovery> RecoverSwitch() => await Wait(new Call(CallKind.RecoverSwitch), CoreJson.Default.Recovery) ?? new(RecoveryKind.Settled);

    /// <summary>되돌리려고 보관하던 로그인을 버리고 다시 전환할 수 있게 한다.</summary>
    public Task<bool> DiscardSwitch() => Wait(new Call(CallKind.DiscardSwitch), CoreJson.Default.Boolean);

    /// <summary>앱을 끝낼 때 부른다. 바꾸기 시작하지 않은 전환을 그만둔다.</summary>
    public Task<bool> StopSwitching() => Wait(new Call(CallKind.StopSwitching), CoreJson.Default.Boolean);

    /// <summary>명령줄로 실행하고 끝난 상태를 돌려준다. 부른 스레드를 막는다.</summary>
    public int Run(IReadOnlyList<string> arguments, string version) =>
        WithHost(callbacks => Native.agentusage_command(
            Text(directory), Text(version), callbacks,
            JsonSerializer.Serialize(arguments, CoreJson.Default.IReadOnlyListString)));

    /// <summary>조회는 답이 올 때까지 스레드를 막으므로 스레드 풀의 자리를 차지하지 않게 한다.</summary>
    private Task<T?> Wait<T>(Call call, JsonTypeInfo<T> type) =>
        Task.Factory.StartNew(
            () => Send(call, type), CancellationToken.None, TaskCreationOptions.LongRunning, TaskScheduler.Default);

    private unsafe T? Send<T>(Call call, JsonTypeInfo<T> type) =>
        WithHost(callbacks => Native.Take(
            Native.agentusage_call(Text(directory), callbacks, JsonSerializer.Serialize(call, CoreJson.Default.Call)), type));

    private static string Text(string value) => JsonSerializer.Serialize(value, CoreJson.Default.String);

    private unsafe T WithHost<T>(Func<Native.HostCallbacks, T> body)
    {
        var handle = GCHandle.Alloc(host);
        try
        {
            return body(new Native.HostCallbacks { Context = GCHandle.ToIntPtr(handle), Call = &OnCall, Release = &OnRelease });
        }
        finally
        {
            handle.Free();
        }
    }

    // Rust가 여러 스레드에서 한꺼번에 부른다.
    [UnmanagedCallersOnly(CallConvs = [typeof(CallConvCdecl)])]
    private static unsafe byte* OnCall(nint context, byte* request)
    {
        var host = (IUsageHost)GCHandle.FromIntPtr(context).Target!;
        var reply = HostReplies.Make(host, MemoryMarshal.CreateReadOnlySpanFromNullTerminated(request));
        return (byte*)Marshal.StringToCoTaskMemUTF8(reply);
    }

    /// <summary>답에는 토큰이 들어 있을 수 있어 지우고 돌려준다.</summary>
    [UnmanagedCallersOnly(CallConvs = [typeof(CallConvCdecl)])]
    private static unsafe void OnRelease(nint context, byte* text) => Marshal.ZeroFreeCoTaskMemUTF8((nint)text);
}

internal static unsafe partial class Native
{
    /// <summary>무엇을 묻든 그 전에 언어를 정한다.</summary>
    static Native() => agentusage_choose_language(Words.IsEnglish ? "\"en\"" : "\"ko\"");

    /// <summary>Rust가 준 답을 읽고 돌려준다. 답이 없으면 null이다.</summary>
    internal static T? Take<T>(byte* reply, JsonTypeInfo<T> type)
    {
        if (reply is null) return default;
        try
        {
            return JsonSerializer.Deserialize(MemoryMarshal.CreateReadOnlySpanFromNullTerminated(reply), type);
        }
        finally
        {
            agentusage_release(reply);
        }
    }

    [StructLayout(LayoutKind.Sequential)]
    internal struct HostCallbacks
    {
        public nint Context;
        public delegate* unmanaged[Cdecl]<nint, byte*, byte*> Call;
        public delegate* unmanaged[Cdecl]<nint, byte*, void> Release;
    }

    [LibraryImport("agentusage_core", StringMarshalling = StringMarshalling.Utf8)]
    [UnmanagedCallConv(CallConvs = [typeof(CallConvCdecl)])]
    [DefaultDllImportSearchPaths(DllImportSearchPath.AssemblyDirectory)]
    internal static partial byte* agentusage_call(string directory, HostCallbacks host, string call);

    [LibraryImport("agentusage_core", StringMarshalling = StringMarshalling.Utf8)]
    [UnmanagedCallConv(CallConvs = [typeof(CallConvCdecl)])]
    [DefaultDllImportSearchPaths(DllImportSearchPath.AssemblyDirectory)]
    internal static partial int agentusage_command(string directory, string version, HostCallbacks host, string arguments);

    [LibraryImport("agentusage_core", StringMarshalling = StringMarshalling.Utf8)]
    [UnmanagedCallConv(CallConvs = [typeof(CallConvCdecl)])]
    [DefaultDllImportSearchPaths(DllImportSearchPath.AssemblyDirectory)]
    internal static partial byte* agentusage_compute(string question);

    [LibraryImport("agentusage_core", StringMarshalling = StringMarshalling.Utf8)]
    [UnmanagedCallConv(CallConvs = [typeof(CallConvCdecl)])]
    [DefaultDllImportSearchPaths(DllImportSearchPath.AssemblyDirectory)]
    private static partial void agentusage_choose_language(string language);

    [LibraryImport("agentusage_core")]
    [UnmanagedCallConv(CallConvs = [typeof(CallConvCdecl)])]
    [DefaultDllImportSearchPaths(DllImportSearchPath.AssemblyDirectory)]
    internal static partial void agentusage_release(byte* text);
}
