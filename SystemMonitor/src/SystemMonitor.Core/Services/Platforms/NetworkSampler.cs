using System.Diagnostics;
using System.Net.NetworkInformation;
using SystemMonitor.Core.Models;

namespace SystemMonitor.Core.Services.Platforms;

/// <summary>
/// Швидкість мережі через System.Net.NetworkInformation (однаково на Windows/Linux/macOS).
/// Рахуємо різницю лічильників по кожному інтерфейсу окремо, щоб поява/зникнення
/// інтерфейсу (Wi-Fi, VPN) не давала хибних стрибків.
/// </summary>
internal sealed class NetworkSampler
{
    // Віртуальні інтерфейси: їх трафік дублює фізичний (VPN, мости, контейнери).
    private static readonly string[] VirtualPrefixes =
    {
        "lo", "docker", "veth", "br-", "virbr", "bridge", "awdl", "llw", "utun",
        "gif", "stf", "anpi", "vmnet", "vboxnet", "vEthernet"
    };

    private Dictionary<string, (long Sent, long Received)> _previous = new();
    private long _previousStamp;

    public NetworkMetrics Sample()
    {
        long now = Stopwatch.GetTimestamp();
        var current = new Dictionary<string, (long Sent, long Received)>();
        long deltaSent = 0, deltaReceived = 0;

        try
        {
            foreach (var nic in NetworkInterface.GetAllNetworkInterfaces())
            {
                if (nic.OperationalStatus != OperationalStatus.Up) continue;
                if (nic.NetworkInterfaceType is NetworkInterfaceType.Loopback or NetworkInterfaceType.Tunnel) continue;
                if (IsVirtual(nic.Name)) continue;

                try
                {
                    var stats = nic.GetIPStatistics();
                    long sent = stats.BytesSent, received = stats.BytesReceived;
                    current[nic.Id] = (sent, received);

                    // Інтерфейс, який ми бачили раніше: додаємо приріст. Новий — лише запам'ятовуємо.
                    if (_previous.TryGetValue(nic.Id, out var prev))
                    {
                        if (sent >= prev.Sent) deltaSent += sent - prev.Sent;
                        if (received >= prev.Received) deltaReceived += received - prev.Received;
                    }
                }
                catch
                {
                    // окремий інтерфейс може не віддавати статистику
                }
            }
        }
        catch
        {
            // немає доступу до списку інтерфейсів
        }

        double seconds = _previousStamp == 0 ? 0 : (now - _previousStamp) / (double)Stopwatch.Frequency;
        _previous = current;
        _previousStamp = now;

        return seconds > 0
            ? new NetworkMetrics(deltaSent / seconds, deltaReceived / seconds)
            : new NetworkMetrics(0, 0);
    }

    private static bool IsVirtual(string name) =>
        VirtualPrefixes.Any(p => name.StartsWith(p, StringComparison.OrdinalIgnoreCase));
}
