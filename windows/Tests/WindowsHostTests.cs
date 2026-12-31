using System.IO.Compression;
using System.Net;
using System.Net.Sockets;
using System.Text;

namespace AgentUsage.Tests;

/// <summary>조회 코드가 정한 요청이 그대로 나가고 답이 그대로 돌아오는지. 이 PC 안에서만 주고받는다.</summary>
[TestClass]
public sealed class WindowsHostTests
{
    [TestMethod]
    public async Task ARequestCarriesItsLoginAndNameAndBringsBackTheAnswer()
    {
        using var home = new FakeHome();
        using var server = new TcpListener(IPAddress.Loopback, 0);
        server.Start();
        var serving = Serve(server, "HTTP/1.1 429 Too Many Requests\r\nRetry-After: 45\r\nSet-Cookie: sessionKey=other\r\nContent-Encoding: gzip\r\n", Zipped("""{"이름":"값"}"""));

        var answer = await new WindowsHost(home.Paths).Http(Query(server, ("Cookie", "sessionKey=key-1"), ("User-Agent", "AgentUsage"), ("Authorization", "Bearer token-1")));

        Assert.AreEqual(new HttpAnswer(429, "45", """{"이름":"값"}"""), answer);
        var lines = (await serving).Split("\r\n");
        CollectionAssert.IsSubsetOf(new[] { "Cookie: sessionKey=key-1", "User-Agent: AgentUsage", "Authorization: Bearer token-1" }, lines);
    }

    [TestMethod]
    public async Task ACookieFromAnAnswerIsNotSentAgain()
    {
        using var home = new FakeHome();
        var host = new WindowsHost(home.Paths);
        using var server = new TcpListener(IPAddress.Loopback, 0);
        server.Start();
        var first = Serve(server, "HTTP/1.1 200 OK\r\nSet-Cookie: sessionKey=other; Path=/\r\n", "{}"u8.ToArray());
        await host.Http(Query(server));
        await first;

        var second = Serve(server, "HTTP/1.1 200 OK\r\n", "{}"u8.ToArray());
        await host.Http(Query(server));

        Assert.DoesNotContain("Cookie", await second);
    }

    [TestMethod]
    public async Task ASilentServerIsGivenUpOn()
    {
        using var home = new FakeHome();
        using var server = new TcpListener(IPAddress.Loopback, 0);
        server.Start();
        Assert.IsNull(await new WindowsHost(home.Paths).Http(Query(server) with { TimeoutSeconds = 0.5 }));
    }

    private static HttpQuery Query(TcpListener server, params (string Name, string Value)[] headers) =>
        new($"http://127.0.0.1:{((IPEndPoint)server.LocalEndpoint).Port}/usage", [.. headers.Select(header => new[] { header.Name, header.Value })], 10);

    private static byte[] Zipped(string text)
    {
        using var zipped = new MemoryStream();
        using (var writer = new GZipStream(zipped, CompressionMode.Compress)) writer.Write(Encoding.UTF8.GetBytes(text));
        return zipped.ToArray();
    }

    /// <returns>받은 요청의 머리글</returns>
    private static async Task<string> Serve(TcpListener server, string head, byte[] body)
    {
        using var client = await server.AcceptTcpClientAsync();
        var stream = client.GetStream();
        var request = new StringBuilder();
        var bytes = new byte[4096];
        while (!request.ToString().Contains("\r\n\r\n"))
        {
            var count = await stream.ReadAsync(bytes);
            if (count == 0) break;
            request.Append(Encoding.UTF8.GetString(bytes, 0, count));
        }
        await stream.WriteAsync(Encoding.UTF8.GetBytes($"{head}Content-Type: application/json; charset=utf-8\r\nContent-Length: {body.Length}\r\nConnection: close\r\n\r\n"));
        await stream.WriteAsync(body);
        return request.ToString();
    }
}
