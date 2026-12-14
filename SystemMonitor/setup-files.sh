#!/usr/bin/env bash
# Запускати з кореня рішення (папка SystemMonitor, де лежить SystemMonitor.sln):
#   bash setup-files.sh
set -e

if [ ! -f SystemMonitor.sln ]; then
  echo "Помилка: запустіть скрипт у папці SystemMonitor (де є SystemMonitor.sln)."
  exit 1
fi

mkdir -p src/SystemMonitor.Core/Models src/SystemMonitor.Core/Services/Platforms
mkdir -p src/SystemMonitor.App/Controls src/SystemMonitor.App/ViewModels src/SystemMonitor.App/Views
rm -f src/SystemMonitor.Core/Class1.cs src/SystemMonitor.App/MainWindow.axaml src/SystemMonitor.App/MainWindow.axaml.cs src/SystemMonitor.App/ViewLocator.cs

# =================== CORE ===================
cat > src/SystemMonitor.Core/Models/CpuMetrics.cs <<'EOF'
namespace SystemMonitor.Core.Models;

/// <summary>Знімок стану процесора.</summary>
/// <param name="UsagePercent">Сумарне завантаження, 0–100.</param>
/// <param name="FrequencyMhz">Частота в МГц; null, якщо ОС її не надає.</param>
/// <param name="LogicalCoreCount">Кількість логічних ядер.</param>
public sealed record CpuMetrics(double UsagePercent, double? FrequencyMhz, int LogicalCoreCount);
EOF

cat > src/SystemMonitor.Core/Models/MemoryMetrics.cs <<'EOF'
namespace SystemMonitor.Core.Models;

/// <summary>Знімок стану оперативної пам'яті (байти).</summary>
public sealed record MemoryMetrics(long TotalBytes, long UsedBytes)
{
    public long FreeBytes => TotalBytes - UsedBytes;

    public double UsagePercent =>
        TotalBytes > 0 ? (double)UsedBytes / TotalBytes * 100.0 : 0.0;
}
EOF

cat > src/SystemMonitor.Core/Services/ISystemMonitorService.cs <<'EOF'
using SystemMonitor.Core.Models;

namespace SystemMonitor.Core.Services;

/// <summary>
/// Кросплатформова абстракція збору метрик. Реалізації stateful
/// (для % CPU потрібні два послідовні виміри), тому реєструються як Singleton.
/// </summary>
public interface ISystemMonitorService
{
    CpuMetrics GetCpuMetrics();
    MemoryMetrics GetMemoryMetrics();
}
EOF

cat > src/SystemMonitor.Core/Services/SystemMonitorServiceFactory.cs <<'EOF'
using SystemMonitor.Core.Services.Platforms;

namespace SystemMonitor.Core.Services;

/// <summary>Обирає реалізацію сервісу залежно від ОС.</summary>
public static class SystemMonitorServiceFactory
{
    public static ISystemMonitorService Create()
    {
        if (OperatingSystem.IsWindows()) return new WindowsSystemMonitorService();
        if (OperatingSystem.IsLinux())   return new LinuxSystemMonitorService();
        if (OperatingSystem.IsMacOS())   return new MacOsSystemMonitorService();

        throw new PlatformNotSupportedException("Ця операційна система не підтримується.");
    }
}
EOF

cat > src/SystemMonitor.Core/Services/Platforms/CpuTickCalculator.cs <<'EOF'
namespace SystemMonitor.Core.Services.Platforms;

/// <summary>
/// Рахує завантаження CPU (%) за різницею двох вимірів лічильників тактів:
/// usage = (1 - Δidle / Δtotal) * 100.
/// </summary>
internal sealed class CpuTickCalculator
{
    private ulong _prevIdle;
    private ulong _prevTotal;
    private double _lastUsage;
    private bool _hasPrevious;

    public double Calculate(ulong idleTicks, ulong totalTicks)
    {
        if (!_hasPrevious)
        {
            _prevIdle = idleTicks;
            _prevTotal = totalTicks;
            _hasPrevious = true;
            return 0;
        }

        if (totalTicks < _prevTotal || idleTicks < _prevIdle)
        {
            _prevIdle = idleTicks;
            _prevTotal = totalTicks;
            return _lastUsage;
        }

        ulong deltaTotal = totalTicks - _prevTotal;
        ulong deltaIdle = idleTicks - _prevIdle;
        _prevIdle = idleTicks;
        _prevTotal = totalTicks;

        if (deltaTotal == 0) return _lastUsage;

        _lastUsage = Math.Clamp((1.0 - (double)deltaIdle / deltaTotal) * 100.0, 0, 100);
        return _lastUsage;
    }
}
EOF

cat > src/SystemMonitor.Core/Services/Platforms/WindowsSystemMonitorService.cs <<'EOF'
using System.Runtime.InteropServices;
using System.Runtime.Versioning;
using SystemMonitor.Core.Models;

namespace SystemMonitor.Core.Services.Platforms;

/// <summary>Windows: kernel32 (GetSystemTimes, GlobalMemoryStatusEx).</summary>
[SupportedOSPlatform("windows")]
public sealed class WindowsSystemMonitorService : ISystemMonitorService
{
    private readonly CpuTickCalculator _cpu = new();

    public WindowsSystemMonitorService()
    {
        ReadCpuTicks(out var idle, out var total);
        _cpu.Calculate(idle, total);
    }

    public CpuMetrics GetCpuMetrics()
    {
        ReadCpuTicks(out var idle, out var total);
        return new CpuMetrics(_cpu.Calculate(idle, total), null, Environment.ProcessorCount);
    }

    public MemoryMetrics GetMemoryMetrics()
    {
        var status = new MEMORYSTATUSEX { dwLength = (uint)Marshal.SizeOf<MEMORYSTATUSEX>() };
        if (!GlobalMemoryStatusEx(ref status))
            throw new InvalidOperationException("GlobalMemoryStatusEx failed.");

        return new MemoryMetrics((long)status.ullTotalPhys,
                                 (long)(status.ullTotalPhys - status.ullAvailPhys));
    }

    private static void ReadCpuTicks(out ulong idle, out ulong total)
    {
        if (!GetSystemTimes(out ulong idleTime, out ulong kernelTime, out ulong userTime))
            throw new InvalidOperationException("GetSystemTimes failed.");

        idle = idleTime;
        total = kernelTime + userTime; // kernelTime вже включає idleTime
    }

    [DllImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool GetSystemTimes(out ulong idle, out ulong kernel, out ulong user);

    [DllImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool GlobalMemoryStatusEx(ref MEMORYSTATUSEX buffer);

    [StructLayout(LayoutKind.Sequential)]
    private struct MEMORYSTATUSEX
    {
        public uint dwLength;
        public uint dwMemoryLoad;
        public ulong ullTotalPhys;
        public ulong ullAvailPhys;
        public ulong ullTotalPageFile;
        public ulong ullAvailPageFile;
        public ulong ullTotalVirtual;
        public ulong ullAvailVirtual;
        public ulong ullAvailExtendedVirtual;
    }
}
EOF

cat > src/SystemMonitor.Core/Services/Platforms/LinuxSystemMonitorService.cs <<'EOF'
using System.Globalization;
using System.Runtime.Versioning;
using SystemMonitor.Core.Models;

namespace SystemMonitor.Core.Services.Platforms;

/// <summary>Linux: /proc/stat, /proc/meminfo, /proc/cpuinfo.</summary>
[SupportedOSPlatform("linux")]
public sealed class LinuxSystemMonitorService : ISystemMonitorService
{
    private readonly CpuTickCalculator _cpu = new();

    public LinuxSystemMonitorService()
    {
        var (idle, total) = ReadCpuTicks();
        _cpu.Calculate(idle, total);
    }

    public CpuMetrics GetCpuMetrics()
    {
        var (idle, total) = ReadCpuTicks();
        return new CpuMetrics(_cpu.Calculate(idle, total), ReadFrequencyMhz(), Environment.ProcessorCount);
    }

    public MemoryMetrics GetMemoryMetrics()
    {
        var info = ReadMemInfoKb();
        long totalKb = info.GetValueOrDefault("MemTotal");

        long availableKb = info.TryGetValue("MemAvailable", out var a)
            ? a
            : info.GetValueOrDefault("MemFree") + info.GetValueOrDefault("Buffers") + info.GetValueOrDefault("Cached");

        return new MemoryMetrics(totalKb * 1024, (totalKb - availableKb) * 1024);
    }

    private static (ulong idle, ulong total) ReadCpuTicks()
    {
        using var reader = new StreamReader("/proc/stat");
        var parts = (reader.ReadLine() ?? throw new InvalidOperationException("/proc/stat is empty"))
            .Split(' ', StringSplitOptions.RemoveEmptyEntries);

        ulong idle = 0, total = 0;
        for (int i = 1; i < parts.Length && i <= 8; i++)
        {
            ulong value = ulong.Parse(parts[i], CultureInfo.InvariantCulture);
            total += value;
            if (i == 4 || i == 5) idle += value; // idle + iowait
        }
        return (idle, total);
    }

    private static Dictionary<string, long> ReadMemInfoKb()
    {
        var result = new Dictionary<string, long>();
        foreach (var line in File.ReadLines("/proc/meminfo"))
        {
            int colon = line.IndexOf(':');
            if (colon < 0) continue;

            var valuePart = line[(colon + 1)..].Trim().Split(' ')[0];
            if (long.TryParse(valuePart, NumberStyles.Integer, CultureInfo.InvariantCulture, out var kb))
                result[line[..colon]] = kb;
        }
        return result;
    }

    private static double? ReadFrequencyMhz()
    {
        try
        {
            var values = File.ReadLines("/proc/cpuinfo")
                .Where(l => l.StartsWith("cpu MHz", StringComparison.Ordinal))
                .Select(l => double.Parse(l[(l.IndexOf(':') + 1)..].Trim(), CultureInfo.InvariantCulture))
                .ToList();
            return values.Count > 0 ? values.Average() : null;
        }
        catch { return null; }
    }
}
EOF

cat > src/SystemMonitor.Core/Services/Platforms/MacOsSystemMonitorService.cs <<'EOF'
using System.Runtime.InteropServices;
using System.Runtime.Versioning;
using SystemMonitor.Core.Models;

namespace SystemMonitor.Core.Services.Platforms;

/// <summary>macOS: Mach API та sysctl з libSystem.</summary>
[SupportedOSPlatform("macos")]
public sealed class MacOsSystemMonitorService : ISystemMonitorService
{
    private const string LibSystem = "/usr/lib/libSystem.dylib";

    private const int HostCpuLoadInfo = 3;
    private const uint HostCpuLoadInfoCount = 4;  // user, system, idle, nice
    private const int HostVmInfo64 = 4;
    private const uint HostVmInfo64Count = 38;    // sizeof(vm_statistics64) / 4

    // Зміщення (байти) полів у vm_statistics64_data_t
    private const int OffWireCount = 12;
    private const int OffPurgeableCount = 88;
    private const int OffCompressorPageCount = 128;
    private const int OffInternalPageCount = 140;

    private readonly uint _host = mach_host_self();
    private readonly long _totalBytes;
    private readonly CpuTickCalculator _cpu = new();

    public MacOsSystemMonitorService()
    {
        _totalBytes = ReadSysctlUInt64("hw.memsize");
        ReadCpuTicks(out var idle, out var total);
        _cpu.Calculate(idle, total);
    }

    public CpuMetrics GetCpuMetrics()
    {
        ReadCpuTicks(out var idle, out var total);
        return new CpuMetrics(_cpu.Calculate(idle, total), null, Environment.ProcessorCount);
    }

    public MemoryMetrics GetMemoryMetrics()
    {
        var buffer = new byte[HostVmInfo64Count * sizeof(uint)];
        uint count = HostVmInfo64Count;

        if (host_statistics64(_host, HostVmInfo64, buffer, ref count) != 0)
            throw new InvalidOperationException("host_statistics64 failed.");

        long wired      = BitConverter.ToUInt32(buffer, OffWireCount);
        long purgeable  = BitConverter.ToUInt32(buffer, OffPurgeableCount);
        long compressed = BitConverter.ToUInt32(buffer, OffCompressorPageCount);
        long @internal  = BitConverter.ToUInt32(buffer, OffInternalPageCount);

        // Як в Activity Monitor: App Memory + Wired + Compressed
        long usedPages = Math.Max(0, @internal - purgeable) + wired + compressed;
        long usedBytes = Math.Min(usedPages * Environment.SystemPageSize, _totalBytes);

        return new MemoryMetrics(_totalBytes, usedBytes);
    }

    private void ReadCpuTicks(out ulong idle, out ulong total)
    {
        var ticks = new uint[HostCpuLoadInfoCount]; // user, system, idle, nice
        uint count = HostCpuLoadInfoCount;

        if (host_statistics(_host, HostCpuLoadInfo, ticks, ref count) != 0)
            throw new InvalidOperationException("host_statistics failed.");

        idle = ticks[2];
        total = (ulong)ticks[0] + ticks[1] + ticks[2] + ticks[3];
    }

    private static long ReadSysctlUInt64(string name)
    {
        nuint size = sizeof(ulong);
        if (sysctlbyname(name, out ulong value, ref size, IntPtr.Zero, 0) != 0)
            throw new InvalidOperationException($"sysctlbyname({name}) failed.");
        return (long)value;
    }

    [DllImport(LibSystem)] private static extern uint mach_host_self();

    [DllImport(LibSystem)]
    private static extern int host_statistics(uint host, int flavor, uint[] info, ref uint count);

    [DllImport(LibSystem)]
    private static extern int host_statistics64(uint host, int flavor, byte[] info, ref uint count);

    [DllImport(LibSystem)]
    private static extern int sysctlbyname(
        [MarshalAs(UnmanagedType.LPStr)] string name,
        out ulong oldp, ref nuint oldlenp, IntPtr newp, nuint newlen);
}
EOF

# =================== APP ===================
cat > src/SystemMonitor.App/Controls/SparklineChart.cs <<'EOF'
using Avalonia;
using Avalonia.Controls;
using Avalonia.Media;

namespace SystemMonitor.App.Controls;

/// <summary>Графік реального часу. Найновіше значення біля правого краю, вісь Y: 0..Maximum.</summary>
public class SparklineChart : Control
{
    public static readonly StyledProperty<IReadOnlyList<double>?> ValuesProperty =
        AvaloniaProperty.Register<SparklineChart, IReadOnlyList<double>?>(nameof(Values));

    public static readonly StyledProperty<IBrush?> StrokeProperty =
        AvaloniaProperty.Register<SparklineChart, IBrush?>(nameof(Stroke), Brushes.DeepSkyBlue);

    public static readonly StyledProperty<double> MaximumProperty =
        AvaloniaProperty.Register<SparklineChart, double>(nameof(Maximum), 100.0);

    public static readonly StyledProperty<int> CapacityProperty =
        AvaloniaProperty.Register<SparklineChart, int>(nameof(Capacity), 60);

    static SparklineChart()
    {
        AffectsRender<SparklineChart>(ValuesProperty, StrokeProperty, MaximumProperty, CapacityProperty);
    }

    public IReadOnlyList<double>? Values { get => GetValue(ValuesProperty); set => SetValue(ValuesProperty, value); }
    public IBrush? Stroke { get => GetValue(StrokeProperty); set => SetValue(StrokeProperty, value); }
    public double Maximum { get => GetValue(MaximumProperty); set => SetValue(MaximumProperty, value); }
    public int Capacity { get => GetValue(CapacityProperty); set => SetValue(CapacityProperty, value); }

    public override void Render(DrawingContext context)
    {
        double w = Bounds.Width, h = Bounds.Height;
        if (w <= 0 || h <= 0) return;

        var gridPen = new Pen(new SolidColorBrush(Colors.White, 0.08), 1);
        for (int i = 1; i < 4; i++)
            context.DrawLine(gridPen, new Point(0, h * i / 4), new Point(w, h * i / 4));

        var values = Values;
        if (values is null || values.Count < 2 || Maximum <= 0) return;

        double step = w / Math.Max(1, Capacity - 1);
        int n = values.Count;

        Point ToPoint(int i) => new(
            w - (n - 1 - i) * step,
            h - Math.Clamp(values[i] / Maximum, 0, 1) * h);

        var line = new StreamGeometry();
        using (var ctx = line.Open())
        {
            ctx.BeginFigure(ToPoint(0), false);
            for (int i = 1; i < n; i++) ctx.LineTo(ToPoint(i));
            ctx.EndFigure(false);
        }

        var area = new StreamGeometry();
        using (var ctx = area.Open())
        {
            ctx.BeginFigure(new Point(ToPoint(0).X, h), true);
            for (int i = 0; i < n; i++) ctx.LineTo(ToPoint(i));
            ctx.LineTo(new Point(w, h));
            ctx.EndFigure(true);
        }

        if (Stroke is ISolidColorBrush solid)
            context.DrawGeometry(new SolidColorBrush(solid.Color, 0.2), null, area);

        context.DrawGeometry(null, new Pen(Stroke, 2, lineJoin: PenLineJoin.Round), line);
    }
}
EOF

cat > src/SystemMonitor.App/ViewModels/ViewModelBase.cs <<'EOF'
using CommunityToolkit.Mvvm.ComponentModel;

namespace SystemMonitor.App.ViewModels;

/// <summary>Базовий клас для всіх ViewModel.</summary>
public abstract class ViewModelBase : ObservableObject { }
EOF

cat > src/SystemMonitor.App/ViewModels/MainViewModel.cs <<'EOF'
using Avalonia.Threading;
using CommunityToolkit.Mvvm.ComponentModel;
using SystemMonitor.Core.Services;

namespace SystemMonitor.App.ViewModels;

/// <summary>Опитує ISystemMonitorService щосекунди та віддає дані у View.</summary>
public partial class MainViewModel : ViewModelBase
{
    private const int HistoryLength = 60;

    private readonly ISystemMonitorService _monitor;
    private readonly DispatcherTimer _timer;
    private readonly List<double> _cpuSamples = new();
    private readonly List<double> _memorySamples = new();

    [ObservableProperty] private double _cpuUsage;
    [ObservableProperty] private int _cpuCores;
    [ObservableProperty] private double _memoryUsage;
    [ObservableProperty] private string _memoryDetails = "—";
    [ObservableProperty] private IReadOnlyList<double> _cpuHistory = Array.Empty<double>();
    [ObservableProperty] private IReadOnlyList<double> _memoryHistory = Array.Empty<double>();

    public MainViewModel(ISystemMonitorService monitor)
    {
        _monitor = monitor;

        _timer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(1) };
        _timer.Tick += (_, _) => Refresh();
        _timer.Start();

        Refresh();
    }

    private void Refresh()
    {
        var cpu = _monitor.GetCpuMetrics();
        CpuUsage = cpu.UsagePercent;
        CpuCores = cpu.LogicalCoreCount;
        CpuHistory = AddSample(_cpuSamples, cpu.UsagePercent);

        var ram = _monitor.GetMemoryMetrics();
        MemoryUsage = ram.UsagePercent;
        MemoryDetails = $"{ToGb(ram.UsedBytes):F1} / {ToGb(ram.TotalBytes):F1} ГБ";
        MemoryHistory = AddSample(_memorySamples, ram.UsagePercent);
    }

    private static double[] AddSample(List<double> samples, double value)
    {
        samples.Add(value);
        if (samples.Count > HistoryLength) samples.RemoveAt(0);
        return samples.ToArray();
    }

    private static double ToGb(long bytes) => bytes / 1024.0 / 1024.0 / 1024.0;
}
EOF

cat > src/SystemMonitor.App/Views/MainWindow.axaml.cs <<'EOF'
using Avalonia.Controls;

namespace SystemMonitor.App.Views;

public partial class MainWindow : Window
{
    public MainWindow() => InitializeComponent();
}
EOF

cat > src/SystemMonitor.App/Views/MainWindow.axaml <<'EOF'
<Window xmlns="https://github.com/avaloniaui"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        xmlns:vm="using:SystemMonitor.App.ViewModels"
        xmlns:controls="using:SystemMonitor.App.Controls"
        x:Class="SystemMonitor.App.Views.MainWindow"
        x:DataType="vm:MainViewModel"
        Title="System Monitor"
        Width="900" Height="480" MinWidth="680" MinHeight="400"
        Background="#14161C">

  <Window.Styles>
    <Style Selector="Border.card">
      <Setter Property="Background" Value="#1E212B"/>
      <Setter Property="CornerRadius" Value="12"/>
      <Setter Property="Padding" Value="20"/>
    </Style>
    <Style Selector="TextBlock.caption">
      <Setter Property="Foreground" Value="#8A90A2"/>
      <Setter Property="FontSize" Value="13"/>
    </Style>
    <Style Selector="TextBlock.value">
      <Setter Property="Foreground" Value="White"/>
      <Setter Property="FontSize" Value="40"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
    </Style>
  </Window.Styles>

  <Grid Margin="24" RowDefinitions="Auto,*">

    <TextBlock Grid.Row="0" Text="System Monitor" Foreground="White"
               FontSize="22" FontWeight="SemiBold" Margin="0,0,0,16"/>

    <Grid Grid.Row="1" ColumnDefinitions="*,*" ColumnSpacing="16">

      <Border Grid.Column="0" Classes="card">
        <Grid RowDefinitions="Auto,Auto,*,Auto" RowSpacing="8">
          <TextBlock Grid.Row="0" Classes="caption" Text="ПРОЦЕСОР (CPU)"/>
          <TextBlock Grid.Row="1" Classes="value"
                     Text="{Binding CpuUsage, StringFormat='{}{0:F1} %'}"/>
          <controls:SparklineChart Grid.Row="2" Margin="0,8"
                                   Values="{Binding CpuHistory}"
                                   Stroke="#4FC3F7" Maximum="100" Capacity="60"/>
          <TextBlock Grid.Row="3" Classes="caption"
                     Text="{Binding CpuCores, StringFormat='Логічних ядер: {0}'}"/>
        </Grid>
      </Border>

      <Border Grid.Column="1" Classes="card">
        <Grid RowDefinitions="Auto,Auto,*,Auto" RowSpacing="8">
          <TextBlock Grid.Row="0" Classes="caption" Text="ОПЕРАТИВНА ПАМ'ЯТЬ (RAM)"/>
          <TextBlock Grid.Row="1" Classes="value"
                     Text="{Binding MemoryUsage, StringFormat='{}{0:F1} %'}"/>
          <controls:SparklineChart Grid.Row="2" Margin="0,8"
                                   Values="{Binding MemoryHistory}"
                                   Stroke="#BA68C8" Maximum="100" Capacity="60"/>
          <TextBlock Grid.Row="3" Classes="caption"
                     Text="{Binding MemoryDetails, StringFormat='Використано: {0}'}"/>
        </Grid>
      </Border>

    </Grid>
  </Grid>
</Window>
EOF

cat > src/SystemMonitor.App/App.axaml <<'EOF'
<Application xmlns="https://github.com/avaloniaui"
             xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
             x:Class="SystemMonitor.App.App"
             RequestedThemeVariant="Dark">
  <Application.Styles>
    <FluentTheme />
  </Application.Styles>
</Application>
EOF

cat > src/SystemMonitor.App/App.axaml.cs <<'EOF'
using Avalonia;
using Avalonia.Controls.ApplicationLifetimes;
using Avalonia.Markup.Xaml;
using Microsoft.Extensions.DependencyInjection;
using SystemMonitor.App.ViewModels;
using SystemMonitor.App.Views;
using SystemMonitor.Core.Services;

namespace SystemMonitor.App;

public partial class App : Application
{
    public override void Initialize() => AvaloniaXamlLoader.Load(this);

    // Composition root: тут інтерфейси зв'язуються з реалізаціями.
    public override void OnFrameworkInitializationCompleted()
    {
        var services = new ServiceCollection();
        services.AddSingleton<ISystemMonitorService>(_ => SystemMonitorServiceFactory.Create());
        services.AddSingleton<MainViewModel>();
        var provider = services.BuildServiceProvider();

        if (ApplicationLifetime is IClassicDesktopStyleApplicationLifetime desktop)
        {
            desktop.MainWindow = new MainWindow
            {
                DataContext = provider.GetRequiredService<MainViewModel>()
            };
        }

        base.OnFrameworkInitializationCompleted();
    }
}
EOF

echo "Файли створено. Збірка..."
dotnet build && dotnet run --project src/SystemMonitor.App
