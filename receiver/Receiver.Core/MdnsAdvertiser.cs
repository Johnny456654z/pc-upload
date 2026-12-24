using System.Buffers.Binary;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Text;

namespace Receiver.Core;

/// <summary>
/// Announces "_pcupload._tcp" on the local network (Bonjour/mDNS) so the iPhone finds the PC
/// without typing an address. Each network card announces only its own address.
/// </summary>
public sealed class MdnsAdvertiser : IDisposable
{
    private static readonly IPAddress Group = IPAddress.Parse("224.0.0.251");
    private static readonly IPEndPoint GroupEndpoint = new(Group, 5353);
    private const string Service = "_pcupload._tcp.local";
    private const string Meta = "_services._dns-sd._udp.local";
    private const ushort A = 1, PTR = 12, TXT = 16, SRV = 33, ANY = 255;

    private readonly string _instance;
    private readonly string _host;
    private readonly int _port;
    private readonly object _gate = new();
    private readonly List<(Socket Socket, IPAddress Address)> _links = [];
    private CancellationTokenSource _cts = new();
    private bool _disposed;

    public MdnsAdvertiser(string pcName, int port)
    {
        var label = pcName.Replace('.', ' ');
        while (Encoding.UTF8.GetByteCount(label) > 60) label = label[..^1];
        _instance = label + "." + Service;
        var host = new string(pcName.Where(char.IsAsciiLetterOrDigit).Take(40).ToArray());
        _host = $"pcupload-{(host.Length > 0 ? host : "pc")}.local";
        _port = port;
    }

    public void Start()
    {
        Rebuild();
        NetworkChange.NetworkAddressChanged += OnNetworkChanged;
    }

    private void OnNetworkChanged(object? s, EventArgs e) => Rebuild();

    public static List<IPAddress> LocalAddresses()
    {
        return NetworkInterface.GetAllNetworkInterfaces()
            .Where(n => n.OperationalStatus == OperationalStatus.Up
                        && n.NetworkInterfaceType != NetworkInterfaceType.Loopback && n.SupportsMulticast)
            .Select(n => n.GetIPProperties())
            .OrderByDescending(p => p.GatewayAddresses.Any(g => !g.Address.Equals(IPAddress.Any)))
            .SelectMany(p => p.UnicastAddresses)
            .Select(u => u.Address)
            .Where(a => a.AddressFamily == AddressFamily.InterNetwork && !a.ToString().StartsWith("169.254."))
            .Distinct()
            .OrderByDescending(IsHomeAddress) // Home networks before VPNs, for anyone typing the address.
            .ToList();
    }

    private static bool IsHomeAddress(IPAddress a)
    {
        var b = a.GetAddressBytes();
        return b[0] == 10 || (b[0] == 192 && b[1] == 168) || (b[0] == 172 && b[1] is >= 16 and < 32);
    }

    private void Rebuild()
    {
        lock (_gate)
        {
            if (_disposed) return;
            CloseLinks();
            _cts = new CancellationTokenSource();
            foreach (var address in LocalAddresses())
            {
                try
                {
                    var s = new Socket(AddressFamily.InterNetwork, SocketType.Dgram, ProtocolType.Udp);
                    s.SetSocketOption(SocketOptionLevel.Socket, SocketOptionName.ReuseAddress, true);
                    s.Bind(new IPEndPoint(IPAddress.Any, 5353));
                    s.SetSocketOption(SocketOptionLevel.IP, SocketOptionName.AddMembership, new MulticastOption(Group, address));
                    s.SetSocketOption(SocketOptionLevel.IP, SocketOptionName.MulticastInterface, address.GetAddressBytes());
                    s.SetSocketOption(SocketOptionLevel.IP, SocketOptionName.MulticastTimeToLive, 255);
                    _links.Add((s, address));
                    _ = ListenAsync(s, address, _cts.Token);
                    _ = AnnounceAsync(s, address, _cts.Token);
                }
                catch (SocketException) { /* That network card can't do multicast; others still can. */ }
            }
        }
    }

    private async Task AnnounceAsync(Socket s, IPAddress address, CancellationToken ct)
    {
        try
        {
            for (var i = 0; ; i++)
            {
                await s.SendToAsync(BuildAnswer(address, 120), GroupEndpoint, ct);
                await Task.Delay(i < 3 ? 1000 : 45_000, ct);
            }
        }
        catch (Exception e) when (e is OperationCanceledException or SocketException or ObjectDisposedException) { }
    }

    private async Task ListenAsync(Socket s, IPAddress address, CancellationToken ct)
    {
        var buffer = new byte[9000];
        while (!ct.IsCancellationRequested)
        {
            try
            {
                var r = await s.ReceiveFromAsync(buffer, new IPEndPoint(IPAddress.Any, 0), ct);
                if (!AsksForUs(buffer.AsSpan(0, r.ReceivedBytes))) continue;
                var answer = BuildAnswer(address, 120);
                await s.SendToAsync(answer, GroupEndpoint, ct);
                await s.SendToAsync(answer, r.RemoteEndPoint, ct);
            }
            catch (SocketException e) when (e.SocketErrorCode is SocketError.ConnectionReset or SocketError.MessageSize) { }
            catch (Exception e) when (e is OperationCanceledException or SocketException or ObjectDisposedException) { return; }
        }
    }

    private bool AsksForUs(ReadOnlySpan<byte> p)
    {
        if (p.Length < 12 || (p[2] & 0x80) != 0) return false;
        int questions = BinaryPrimitives.ReadUInt16BigEndian(p[4..]), pos = 12;
        for (var i = 0; i < questions; i++)
        {
            var name = ReadName(p, ref pos);
            if (name is null || pos + 4 > p.Length) return false;
            pos += 4;
            if (new[] { Service, _instance, _host, Meta }.Any(n => n.Equals(name, StringComparison.OrdinalIgnoreCase))) return true;
        }
        return false;
    }

    private static string? ReadName(ReadOnlySpan<byte> p, ref int pos)
    {
        var labels = new List<string>();
        int at = pos, jumps = 0;
        var jumped = false;
        while (true)
        {
            if (at >= p.Length) return null;
            int len = p[at];
            if (len == 0) { if (!jumped) pos = at + 1; return string.Join('.', labels); }
            if ((len & 0xC0) == 0xC0)
            {
                if (at + 1 >= p.Length || ++jumps > 20) return null;
                if (!jumped) pos = at + 2;
                jumped = true;
                at = ((len & 0x3F) << 8) | p[at + 1];
                continue;
            }
            if (at + 1 + len > p.Length) return null;
            labels.Add(Encoding.UTF8.GetString(p.Slice(at + 1, len)));
            at += len + 1;
        }
    }

    private byte[] BuildAnswer(IPAddress address, uint ttl)
    {
        var o = new MemoryStream();
        void U16(int v) { o.WriteByte((byte)(v >> 8)); o.WriteByte((byte)v); }
        void Record(byte[] name, ushort type, bool unique, byte[] data)
        {
            o.Write(name);
            U16(type);
            U16(unique ? 0x8001 : 1);
            U16((int)(ttl >> 16)); U16((int)(ttl & 0xFFFF));
            U16(data.Length);
            o.Write(data);
        }
        U16(0); U16(0x8400); U16(0); U16(5); U16(0); U16(0);
        Record(Name(Service), PTR, false, InstanceName());
        Record(Name(Meta), PTR, false, Name(Service));
        Record(InstanceName(), SRV, true, [0, 0, 0, 0, (byte)(_port >> 8), (byte)_port, .. Name(_host)]);
        Record(InstanceName(), TXT, true, [.. Text("v=1"), .. Text($"port={_port}"), .. Text($"ip={address}")]);
        Record(Name(_host), A, true, address.GetAddressBytes());
        return o.ToArray();
    }

    private static byte[] Text(string s) => [(byte)s.Length, .. Encoding.ASCII.GetBytes(s)];
    private byte[] InstanceName() => Name(_instance);

    private static byte[] Name(string dotted)
    {
        var o = new List<byte>();
        foreach (var label in dotted.Split('.'))
        {
            var b = Encoding.UTF8.GetBytes(label);
            o.Add((byte)b.Length);
            o.AddRange(b);
        }
        o.Add(0);
        return [.. o];
    }

    private void CloseLinks()
    {
        _cts.Cancel();
        foreach (var (s, a) in _links)
        {
            try { if (_disposed) s.SendTo(BuildAnswer(a, 0), GroupEndpoint); } catch (Exception e) when (e is SocketException or ObjectDisposedException) { }
            s.Dispose();
        }
        _links.Clear();
    }

    public void Dispose()
    {
        NetworkChange.NetworkAddressChanged -= OnNetworkChanged;
        lock (_gate) { _disposed = true; CloseLinks(); }
    }
}
