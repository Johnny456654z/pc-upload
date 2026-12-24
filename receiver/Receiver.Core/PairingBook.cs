using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace Receiver.Core;

public sealed record AllowedDevice(string Id, string Name, string Key);
public sealed record PairRequest(string Id, string Name, string Code);
public sealed record PairReply(string State, string Id, string Name, string Key);

/// <summary>
/// Remembers which iPhones may send here. Each side has its own private key; the two public keys
/// combine into a shared one that signs every request, so no secret is typed, built in or sent.
/// </summary>
public sealed class PairingBook
{
    private sealed class Saved
    {
        public string PrivateKey { get; set; } = "";
        public List<AllowedDevice> Devices { get; set; } = [];
    }

    private static readonly JsonSerializerOptions Json = new(JsonSerializerDefaults.Web) { WriteIndented = true };
    // The iPhone asks again every second. If it stops, so does the question on the PC.
    private static readonly TimeSpan Patience = TimeSpan.FromSeconds(6);
    private readonly object _gate = new();
    private readonly string _file;
    private readonly Saved _saved;
    private readonly ECDiffieHellman _mine;
    private readonly byte[] _publicKey;
    private readonly Dictionary<string, byte[]> _shared = [];
    private AllowedDevice? _asking;
    private DateTime _askedAt;
    private (string Id, DateTime At) _refused = ("", DateTime.MinValue);

    public PairingBook(string file)
    {
        _file = file;
        try { _saved = JsonSerializer.Deserialize<Saved>(File.ReadAllText(file), Json) ?? new(); }
        catch (Exception e) when (e is FileNotFoundException or JsonException) { _saved = new(); }
        _mine = ECDiffieHellman.Create(ECCurve.NamedCurves.nistP256);
        if (_saved.PrivateKey.Length > 0) _mine.ImportPkcs8PrivateKey(Convert.FromBase64String(_saved.PrivateKey), out _);
        else
        {
            _saved.PrivateKey = Convert.ToBase64String(_mine.ExportPkcs8PrivateKey());
            Save();
        }
        var q = _mine.ExportParameters(false).Q;
        _publicKey = [4, .. q.X!, .. q.Y!];
    }

    public string Id => IdOf(_publicKey);

    public List<AllowedDevice> Devices { get { lock (_gate) return [.. _saved.Devices]; } }

    /// <summary>The iPhone waiting for an answer right now, if any.</summary>
    public PairRequest? Pending
    {
        get
        {
            lock (_gate)
            {
                if (_asking is null || DateTime.UtcNow - _askedAt > Patience) return null;
                return new PairRequest(_asking.Id, _asking.Name, CodeFor(Convert.FromBase64String(_asking.Key)));
            }
        }
    }

    public PairReply Handle(string? name, string? key, bool ask, string pcName)
    {
        var bytes = ParseKey(key);
        var id = IdOf(bytes);
        lock (_gate)
        {
            return new PairReply(State(), Id, pcName, Convert.ToBase64String(_publicKey));

            string State()
            {
                if (_saved.Devices.Any(d => d.Id == id)) return "allowed";
                if (!ask) return "new";
                var now = DateTime.UtcNow;
                if (_refused.Id == id && now - _refused.At < TimeSpan.FromSeconds(5)) return "refused";
                if (_asking is not null && _asking.Id != id && now - _askedAt <= Patience) return "waiting"; // One question at a time.
                _asking = new AllowedDevice(id, Clean(name), Convert.ToBase64String(bytes));
                _askedAt = now;
                return "waiting";
            }
        }
    }

    public void Answer(string id, bool allow)
    {
        lock (_gate)
        {
            if (_asking?.Id != id) return;
            if (allow)
            {
                _saved.Devices.Add(_asking);
                Save();
            }
            else _refused = (id, DateTime.UtcNow);
            _asking = null;
        }
    }

    public void Remove(string id)
    {
        lock (_gate)
        {
            _saved.Devices.RemoveAll(d => d.Id == id);
            _shared.Remove(id);
            Save();
        }
    }

    /// <summary>The key for signing messages with this iPhone, or null if it hasn't been allowed.</summary>
    public byte[]? SharedKey(string id)
    {
        lock (_gate)
        {
            if (_shared.TryGetValue(id, out var known)) return known;
            var device = _saved.Devices.FirstOrDefault(d => d.Id == id);
            if (device is null) return null;
            using var theirs = Import(Convert.FromBase64String(device.Key));
            return _shared[id] = _mine.DeriveKeyFromHash(theirs.PublicKey, HashAlgorithmName.SHA256, null, "pcupload-v1"u8.ToArray());
        }
    }

    /// <summary>Shown on both screens so you can tell it's your iPhone that is asking.</summary>
    private string CodeFor(byte[] theirs)
    {
        var hash = SHA256.HashData([.. theirs, .. _publicKey]);
        return ((hash[0] << 16 | hash[1] << 8 | hash[2]) % 10000).ToString("0000");
    }

    private static string IdOf(byte[] key) => Convert.ToHexStringLower(SHA256.HashData(key))[..32];

    private static string Clean(string? name)
    {
        var text = new string((name ?? "").Where(c => !char.IsControl(c)).Take(40).ToArray()).Trim();
        return text.Length > 0 ? text : "iPhone";
    }

    private static byte[] ParseKey(string? key)
    {
        try
        {
            var bytes = Convert.FromBase64String(key ?? "");
            if (bytes.Length != 65 || bytes[0] != 4) throw new FormatException();
            using var valid = Import(bytes);
            return bytes;
        }
        catch (Exception e) when (e is FormatException or CryptographicException)
        {
            throw new ReceiverException(400, "The iPhone's key was unreadable. Update the app.");
        }
    }

    private static ECDiffieHellman Import(byte[] k) => ECDiffieHellman.Create(new ECParameters
    {
        Curve = ECCurve.NamedCurves.nistP256, Q = new ECPoint { X = k[1..33], Y = k[33..65] }
    });

    private void Save()
    {
        var temporary = _file + ".new";
        File.WriteAllText(temporary, JsonSerializer.Serialize(_saved, Json));
        File.Move(temporary, _file, true);
    }
}
