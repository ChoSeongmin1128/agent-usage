using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace AgentUsage;

/// <summary>앱에 저장한 claude.ai 로그인 하나</summary>
/// <param name="Id">세션 키의 지문에서 만든다. 다시 로그인하면 바뀐다.</param>
/// <param name="Key">이 PC의 이 사용자만 풀 수 있게 잠근 세션 키</param>
/// <param name="Organizations">이 로그인으로 보일 조직. 로그인한 계정은 모두 같다.</param>
public sealed record WebLogin(string Id, byte[] Key, IReadOnlyList<Owner> Organizations);

/// <summary>claude.ai 로그인 목록. 계정 하나에 로그인 하나만 둔다. 명령줄도 같은 파일을 읽으므로 늘 새로 읽는다.</summary>
public sealed class WebLogins(string file)
{
    /// <summary>파일에 적힌 로그인 하나. 이 판이 읽지 못하는 것은 <c>Login</c>이 null이고, 다시 쓸 때 그대로 남긴다.</summary>
    private readonly record struct Entry(JsonElement Text, WebLogin? Login);

    public IReadOnlyList<WebLogin> All => Known(JsonFile.Read(file) is { } stored ? Entries(stored) : []);

    private static WebLogin[] Known(IEnumerable<Entry> entries) => [.. entries.Select(entry => entry.Login).OfType<WebLogin>()];

    private static Entry[] Entries(JsonElement stored)
    {
        if (!stored.TryGetProperty("logins", out var logins) || logins.ValueKind != JsonValueKind.Array) return [];
        return [.. logins.EnumerateArray().Select(text =>
        {
            try
            {
                return new Entry(text, text.Deserialize(WebLoginsJson.Default.WebLogin));
            }
            catch (JsonException)
            {
                return new Entry(text, null);
            }
        })];
    }

    /// <summary>목록을 한 번 읽어 바꾼다. 파일이 있는데 읽지 못하면 다른 계정의 로그인을 지우지 않게 쓰지 않는다.</summary>
    private void Change(Func<IReadOnlyList<WebLogin>, IEnumerable<WebLogin>> change)
    {
        Entry[] entries = [];
        if (File.Exists(file)) entries = Entries(JsonFile.Read(file) ?? throw new IOException(Say("저장한 웹 로그인을 읽지 못했습니다.", "Couldn't read the saved web logins.")));
        var logins = change(Known(entries)).Select(login => JsonSerializer.SerializeToElement(login, WebLoginsJson.Default.WebLogin));
        var stored = new Stored([.. entries.Where(entry => entry.Login is null).Select(entry => entry.Text), .. logins]);
        AtomicFile.Write(file, JsonSerializer.Serialize(stored, WebLoginsJson.Default.Stored));
    }

    /// <summary>다른 PC에서 옮겨 온 파일이면 풀 수 없다.</summary>
    public string? SessionKey(string id)
    {
        if (All.FirstOrDefault(login => login.Id == id) is not { } login) return null;
        try
        {
            return Encoding.UTF8.GetString(ProtectedData.Unprotect(login.Key, null, DataProtectionScope.CurrentUser));
        }
        catch (CryptographicException)
        {
            return null;
        }
    }

    /// <summary>같은 계정의 예전 로그인이 있으면 보이던 조직을 이어받고 예전 키를 지운다.</summary>
    /// <param name="available">이 로그인으로 볼 수 있는 조직. 사용량을 볼 가능성이 큰 것이 먼저다.</param>
    /// <param name="wanted">보일 조직. 없으면 맨 앞의 것을 보인다.</param>
    public void Save(string sessionKey, IReadOnlyList<Owner> available, string? wanted) => Change(all =>
    {
        var previous = all.Where(login => login.Organizations.Any(owner => owner.AccountId == available[0].AccountId)).ToList();
        var known = previous.SelectMany(login => login.Organizations).Select(owner => owner.OrganizationId).Append(wanted).ToHashSet();
        var shown = available.Where(owner => known.Contains(owner.OrganizationId)).ToList();
        var login = new WebLogin(
            IdOf(sessionKey), ProtectedData.Protect(Encoding.UTF8.GetBytes(sessionKey), null, DataProtectionScope.CurrentUser),
            shown.Count == 0 ? [available[0]] : shown);
        return all.Where(other => other.Id != login.Id && previous.All(old => old.Id != other.Id)).Append(login);
    });

    /// <summary>보일 조직을 바꾼다. 하나도 없으면 화면에서 이 로그인을 지울 수도 없어 그대로 둔다.</summary>
    public void Show(string id, IReadOnlyList<Owner> organizations)
    {
        if (organizations.Count > 0) Change(all => all.Select(login => login.Id == id ? login with { Organizations = organizations } : login));
    }

    public void Remove(string id) => Change(all => all.Where(login => login.Id != id));

    internal sealed record Stored(IReadOnlyList<JsonElement> Logins);

    public static string IdOf(string sessionKey) => "web-" + Convert.ToHexStringLower(SHA256.HashData(Encoding.UTF8.GetBytes(sessionKey)))[..16];

    /// <summary>쿠키 문자열(<c>sessionKey=...; ...</c>)이나 따옴표로 감싼 값을 붙여 넣어도 키만 남긴다.</summary>
    public static string Normalize(string text)
    {
        const string name = "sessionKey=";
        var value = text.Trim();
        if (value.StartsWith(name, StringComparison.OrdinalIgnoreCase)) value = value[name.Length..];
        return value.Split(';')[0].Trim().Trim('"');
    }
}

[JsonSourceGenerationOptions(PropertyNamingPolicy = JsonKnownNamingPolicy.SnakeCaseLower, RespectNullableAnnotations = true, RespectRequiredConstructorParameters = true)]
[JsonSerializable(typeof(WebLogins.Stored))]
[JsonSerializable(typeof(WebLogin))]
internal sealed partial class WebLoginsJson : JsonSerializerContext;
