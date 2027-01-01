using System.Net;
using System.Net.Sockets;
using System.Threading;
namespace Qing;

// Announce only the public endpoint on the selected LAN interface.
sealed class Discovery : IDisposable
{
    readonly UdpClient socket = new();
    readonly Timer timer;
    readonly IPEndPoint group = new(IPAddress.Parse("224.0.0.251"), 5353);
    readonly byte[] announcement;
    public Discovery(IPAddress address, int port, string url)
    {
        var label = "QingPan-" + address.ToString().Replace('.', '-') + "-" + port;
        var service = "_qingpan._tcp.local";
        var instance = label + "." + service;
        var host = label + ".local";
        var bytes = new List<byte>();
        void Word(int n) { bytes.Add((byte)(n >> 8)); bytes.Add((byte)n); }
        void Text(string s) { bytes.Add((byte)s.Length); bytes.AddRange(Encoding.ASCII.GetBytes(s)); }
        void Name(string name) { foreach (var part in name.Split('.')) Text(part); bytes.Add(0); }
        void Answer(string owner, int type, Action value)
        {
            Name(owner); Word(type); Word(type == 12 ? 1 : 0x8001); Word(0); Word(30);
            var pos = bytes.Count; Word(0); value(); bytes[pos + 1] = checked((byte)(bytes.Count - pos - 2));
        }
        Word(0); Word(0x8400); Word(0); Word(4); Word(0); Word(0);
        Answer(service, 12, () => Name(instance));
        Answer(instance, 33, () => { Word(0); Word(0); Word(port); Name(host); });
        Answer(instance, 16, () => Text("url=" + url));
        Answer(host, 1, () => bytes.AddRange(address.GetAddressBytes()));
        announcement = bytes.ToArray();
        try
        {
            socket.Client.SetSocketOption(SocketOptionLevel.Socket, SocketOptionName.ReuseAddress, true);
            socket.Client.Bind(new IPEndPoint(address, 5353));
            socket.Client.SetSocketOption(SocketOptionLevel.IP, SocketOptionName.MulticastInterface, address.GetAddressBytes());
            socket.Client.SetSocketOption(SocketOptionLevel.IP, SocketOptionName.MulticastTimeToLive, 1);
            timer = new Timer(Send, null, 0, 8000);
        }
        catch { socket.Dispose(); throw; }
    }
    void Send(object? state) { try { socket.Send(announcement, announcement.Length, group); } catch (SocketException) { } catch (ObjectDisposedException) { } }
    public void Dispose() { timer.Dispose(); socket.Dispose(); }
}
