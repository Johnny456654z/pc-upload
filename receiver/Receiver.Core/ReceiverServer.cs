using System.Globalization;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using Microsoft.AspNetCore.Builder;
using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Http.Features;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Logging;

namespace Receiver.Core;

public sealed record ReceiverOptions(string MainFolder, int Port, string PcName);

/// <summary>
/// The HTTP side. Apart from asking to be allowed, every request names its iPhone and is signed:
/// HMAC-SHA256(shared key, METHOD \n target \n unixSeconds \n sha256(body)).
/// </summary>
public sealed class ReceiverServer : IAsyncDisposable
{
    private const long MaxChunk = 64L * 1024 * 1024;
    private const long MaxJson = 64 * 1024;
    private static readonly JsonSerializerOptions Json = new(JsonSerializerDefaults.Web);
    private readonly ReceiverOptions _options;
    private readonly PairingBook _book;
    private WebApplication? _app;
    private long _lastSeenTicks;

    public ReceiverServer(ReceiverOptions options, PairingBook book)
    {
        _options = options;
        _book = book;
        Store = new UploadStore(options.MainFolder);
    }

    public UploadStore Store { get; }

    /// <summary>When a correctly signed request last arrived, or null if none has yet.</summary>
    public DateTime? LastSeen => Interlocked.Read(ref _lastSeenTicks) is > 0 and var t ? new DateTime(t, DateTimeKind.Utc) : null;

    public async Task StartAsync()
    {
        var builder = WebApplication.CreateSlimBuilder();
        builder.Logging.ClearProviders();
        builder.WebHost.ConfigureKestrel(k =>
        {
            k.ListenAnyIP(_options.Port);
            k.Limits.MaxRequestBodySize = MaxChunk;
            k.AddServerHeader = false;
        });
        var app = builder.Build();
        app.Run(HandleAsync);
        await app.StartAsync();
        _app = app;
    }

    private async Task HandleAsync(HttpContext c)
    {
        try
        {
            if (c.Request.Method == "POST" && c.Request.Path == "/v1/pair")
            {
                var ask = await ReadJson<PairBody>(c, null);
                await Reply(c, _book.Handle(ask.Name, ask.Key, ask.Ask, _options.PcName));
                return;
            }
            var (bodyHash, key) = Authorize(c.Request);
            Interlocked.Exchange(ref _lastSeenTicks, DateTime.UtcNow.Ticks);
            var ct = c.RequestAborted;
            var path = c.Request.Path.Value ?? "";
            switch (c.Request.Method, path)
            {
                case ("GET", "/v1/hello"):
                    var nonce = c.Request.Query["n"].ToString();
                    await Reply(c, new
                    {
                        name = _options.PcName,
                        mainFolder = MainFolderName(),
                        freeBytes = Store.FreeBytes(),
                        version = 1,
                        proof = Sign(key, $"hello\n{nonce}")
                    });
                    return;
                case ("POST", "/v1/folders/list"):
                    var list = await ReadJson<PathBody>(c, bodyHash);
                    await Reply(c, new
                    {
                        folders = Store.ListFolders(list.Path),
                        files = Store.CountFiles(PathRules.Resolve(Store.MainFolder, list.Path))
                    });
                    return;
                case ("POST", "/v1/folders/create"):
                    var create = await ReadJson<CreateBody>(c, bodyHash);
                    await Reply(c, Store.CreateFolder(create.Parent, create.Name));
                    return;
                case ("POST", "/v1/uploads/begin"):
                    await Reply(c, await Store.BeginAsync(await ReadJson<BeginRequest>(c, bodyHash), ct));
                    return;
            }

            var parts = path.Split('/');
            if (parts is ["", "v1", "uploads", var id, var action])
            {
                if (action == "chunk" && c.Request.Method == "PUT")
                {
                    if (!long.TryParse(c.Request.Query["offset"], NumberStyles.None, CultureInfo.InvariantCulture, out var offset))
                        throw new ReceiverException(400, "Missing offset.");
                    await Reply(c, new { offset = await Store.WriteChunkAsync(id, offset, c.Request.Body, bodyHash, ct) });
                    return;
                }
                if (action == "finish" && c.Request.Method == "POST")
                {
                    await Reply(c, new { name = await Store.FinishAsync(id, ct) });
                    return;
                }
            }
            throw new ReceiverException(404, "Not found.");
        }
        catch (ReceiverException e) { await Fail(c, e.Status, e.Message, e.Offset); }
        catch (OperationCanceledException) { c.Abort(); }
        catch (BadHttpRequestException e) { await Fail(c, e.StatusCode, "The connection dropped partway."); }
        catch (JsonException) { await Fail(c, 400, "The phone sent something unreadable."); }
        catch (UnauthorizedAccessException) { await Fail(c, 500, "Windows wouldn't let the receiver write to that folder."); }
        catch (IOException) { await Fail(c, 500, "The PC couldn't save the file. Check that the drive is connected."); }
    }

    private string MainFolderName()
    {
        var name = Path.GetFileName(Store.MainFolder.TrimEnd('/', '\\'));
        return name.Length > 0 ? name : Store.MainFolder;
    }

    private static string Sign(byte[] key, string text) =>
        Convert.ToHexStringLower(HMACSHA256.HashData(key, Encoding.UTF8.GetBytes(text)));

    private (string BodyHash, byte[] Key) Authorize(HttpRequest r)
    {
        var key = _book.SharedKey(r.Headers["X-PU-Device"].ToString())
                  ?? throw new ReceiverException(401, "This iPhone hasn't been allowed on the PC.");
        var time = r.Headers["X-PU-Time"].ToString();
        var body = r.Headers["X-PU-Body"].ToString();
        var sign = r.Headers["X-PU-Sign"].ToString();
        var target = r.HttpContext.Features.Get<IHttpRequestFeature>()!.RawTarget;
        var expected = Sign(key, $"{r.Method}\n{target}\n{time}\n{body}");
        if (!CryptographicOperations.FixedTimeEquals(Encoding.ASCII.GetBytes(expected), Encoding.UTF8.GetBytes(sign)))
            throw new ReceiverException(401, "This iPhone couldn't be recognized.");
        // Chunks may sit in the iPhone's background queue for a while; replaying one is harmless
        // because it only fits at the exact offset it was signed for.
        var allowed = target.Contains("/chunk?", StringComparison.Ordinal) ? 172_800 : 900;
        if (!long.TryParse(time, out var t) || Math.Abs(DateTimeOffset.UtcNow.ToUnixTimeSeconds() - t) > allowed)
            throw new ReceiverException(403, "The clocks on the iPhone and PC don't match. Set both to automatic time.");
        return (body, key);
    }

    private static async Task<T> ReadJson<T>(HttpContext c, string? expectedSha)
    {
        if (c.Request.ContentLength is null or > MaxJson) throw new ReceiverException(413, "Request too large.");
        using var ms = new MemoryStream();
        await c.Request.Body.CopyToAsync(ms, c.RequestAborted);
        var bytes = ms.ToArray();
        if (expectedSha is not null && !Convert.ToHexStringLower(SHA256.HashData(bytes)).Equals(expectedSha, StringComparison.OrdinalIgnoreCase))
            throw new ReceiverException(401, "The request was changed on the way.");
        return JsonSerializer.Deserialize<T>(bytes, Json) ?? throw new ReceiverException(400, "Empty request.");
    }

    private static Task Reply(HttpContext c, object value) => c.Response.WriteAsJsonAsync(value, value.GetType(), Json);

    private static async Task Fail(HttpContext c, int status, string message, long? offset = null)
    {
        if (c.Response.HasStarted || c.RequestAborted.IsCancellationRequested) return;
        c.Response.StatusCode = status;
        await c.Response.WriteAsJsonAsync(new { error = message, offset }, Json);
    }

    public async ValueTask DisposeAsync()
    {
        if (_app is null) return;
        using var limit = new CancellationTokenSource(TimeSpan.FromSeconds(2));
        try { await _app.StopAsync(limit.Token); } catch (OperationCanceledException) { }
        await _app.DisposeAsync();
        _app = null;
    }

    private sealed record PairBody(string? Name, string? Key, bool Ask);
    private sealed record PathBody(string Path);
    private sealed record CreateBody(string Parent, string Name);
}
