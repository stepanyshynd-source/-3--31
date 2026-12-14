using System.Diagnostics;
using System.Globalization;
using System.Text.RegularExpressions;
using SystemMonitor.Core.Models;

namespace SystemMonitor.Core.Services.Platforms;

/// <summary>macOS: дисковий ввід-вивід зі статистики IOBlockStorageDriver (утиліта ioreg).</summary>
public sealed partial class MacOsSystemMonitorService
{
    private static readonly Regex BytesRead = new(@"""Bytes \(Read\)""\s*=\s*(\d+)", RegexOptions.Compiled);
    private static readonly Regex BytesWritten = new(@"""Bytes \(Write\)""\s*=\s*(\d+)", RegexOptions.Compiled);

    private readonly RateCounter _readRate = new();
    private readonly RateCounter _writeRate = new();

    protected override DiskThroughput ReadDiskThroughput()
    {
        try
        {
            var info = new ProcessStartInfo("/usr/sbin/ioreg", "-c IOBlockStorageDriver -r -w0")
            {
                RedirectStandardOutput = true,
                UseShellExecute = false,
                CreateNoWindow = true
            };

            using var process = Process.Start(info);
            if (process is null) return new DiskThroughput(0, 0);

            string output = process.StandardOutput.ReadToEnd();
            process.WaitForExit(2000);

            return new DiskThroughput(
                _readRate.Update(Sum(BytesRead, output)),
                _writeRate.Update(Sum(BytesWritten, output)));
        }
        catch
        {
            return new DiskThroughput(0, 0);
        }
    }

    /// <summary>Сума значень за всіма знайденими накопичувачами.</summary>
    private static ulong Sum(Regex regex, string text)
    {
        ulong total = 0;
        foreach (Match match in regex.Matches(text))
        {
            if (ulong.TryParse(match.Groups[1].Value, NumberStyles.None, CultureInfo.InvariantCulture, out var value))
                total += value;
        }
        return total;
    }
}
