using System.Globalization;
using SystemMonitor.Core.Models;

namespace SystemMonitor.Core.Services.Platforms;

/// <summary>Linux: дисковий ввід-вивід з /proc/diskstats.</summary>
public sealed partial class LinuxSystemMonitorService
{
    private const int SectorSize = 512; // /proc/diskstats завжди рахує сектори по 512 байт

    private readonly RateCounter _readRate = new();
    private readonly RateCounter _writeRate = new();

    protected override DiskThroughput ReadDiskThroughput()
    {
        ulong readSectors = 0, writtenSectors = 0;

        try
        {
            foreach (var line in File.ReadLines("/proc/diskstats"))
            {
                // поля: 0 major, 1 minor, 2 назва, 5 секторів прочитано, 9 секторів записано
                var parts = line.Split(' ', StringSplitOptions.RemoveEmptyEntries);
                if (parts.Length < 10) continue;

                string name = parts[2];
                if (name.StartsWith("loop") || name.StartsWith("ram") ||
                    name.StartsWith("dm-") || name.StartsWith("zram")) continue;

                // Лише цілі пристрої (sda, nvme0n1), без розділів (sda1) — інакше подвійний підрахунок.
                if (!Directory.Exists("/sys/block/" + name)) continue;

                readSectors += ulong.Parse(parts[5], CultureInfo.InvariantCulture);
                writtenSectors += ulong.Parse(parts[9], CultureInfo.InvariantCulture);
            }
        }
        catch
        {
            return new DiskThroughput(0, 0);
        }

        return new DiskThroughput(
            _readRate.Update(readSectors * SectorSize),
            _writeRate.Update(writtenSectors * SectorSize));
    }
}
