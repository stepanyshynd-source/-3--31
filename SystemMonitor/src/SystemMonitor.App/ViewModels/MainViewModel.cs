using System.Globalization;
using System.Runtime.InteropServices;
using System.Text;
using Avalonia.Threading;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using SystemMonitor.Core.Services;

namespace SystemMonitor.App.ViewModels;

/// <summary>Вкладки застосунку.</summary>
public enum AppTab { Overview, Disk, Network, Processes, Temperature, Battery, DiskHealth, Settings }

/// <summary>Головна ViewModel: опитує ISystemMonitorService за таймером, керує вкладками й паузою.</summary>
public partial class MainViewModel : ViewModelBase
{
    private const int MaxLogLength = 3600;            // скільки вимірів тримати для експорту
    private const double MinDiskScale = 1024 * 1024;  // мінімальна шкала графіків диска: 1 МБ/с
    private const double MinNetScale = 64 * 1024;     // мінімальна шкала графіків мережі: 64 КБ/с

    private readonly ISystemMonitorService _monitor;
    private readonly DispatcherTimer _timer;

    private readonly HistorySeries _cpuSeries = new();
    private readonly HistorySeries _memorySeries = new();
    private readonly HistorySeries _diskReadSeries = new();
    private readonly HistorySeries _diskWriteSeries = new();
    private readonly HistorySeries _netRecvSeries = new();
    private readonly HistorySeries _netSentSeries = new();

    private double _netRecvTotal; // байти за сеанс (наближено: швидкість × інтервал)
    private double _netSentTotal;

    private readonly record struct LogEntry(
        DateTime Time, double Cpu, double Ram,
        double DiskRead, double DiskWrite, double NetSent, double NetRecv,
        double? CpuTemp, double? Battery);

    private readonly List<LogEntry> _log = new();

    // ---- Вкладки ----
    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(IsOverviewTab))]
    [NotifyPropertyChangedFor(nameof(IsDiskTab))]
    [NotifyPropertyChangedFor(nameof(IsNetworkTab))]
    [NotifyPropertyChangedFor(nameof(IsProcessesTab))]
    [NotifyPropertyChangedFor(nameof(IsTemperatureTab))]
    [NotifyPropertyChangedFor(nameof(IsBatteryTab))]
    [NotifyPropertyChangedFor(nameof(IsDiskHealthTab))]
    [NotifyPropertyChangedFor(nameof(IsSettingsTab))]
    private AppTab _currentTab = AppTab.Overview;

    public bool IsOverviewTab => CurrentTab == AppTab.Overview;
    public bool IsDiskTab => CurrentTab == AppTab.Disk;
    public bool IsNetworkTab => CurrentTab == AppTab.Network;
    public bool IsProcessesTab => CurrentTab == AppTab.Processes;
    public bool IsTemperatureTab => CurrentTab == AppTab.Temperature;
    public bool IsBatteryTab => CurrentTab == AppTab.Battery;
    public bool IsDiskHealthTab => CurrentTab == AppTab.DiskHealth;
    public bool IsSettingsTab => CurrentTab == AppTab.Settings;

    public ProcessesViewModel Processes { get; }
    public SettingsViewModel Settings { get; }
    public SensorsViewModel Sensors { get; }
    public DiskHealthViewModel DiskHealth { get; }
    public string SystemInfo { get; }

    // ---- CPU ----
    [ObservableProperty] private double _cpuUsage;
    [ObservableProperty] private int _cpuCores;
    [ObservableProperty] private IReadOnlyList<double> _cpuHistory = Array.Empty<double>();
    [ObservableProperty] private double _cpuMin;
    [ObservableProperty] private double _cpuAvg;
    [ObservableProperty] private double _cpuMax;

    // ---- RAM ----
    [ObservableProperty] private double _memoryUsage;
    [ObservableProperty] private string _memoryDetails = "—";
    [ObservableProperty] private IReadOnlyList<double> _memoryHistory = Array.Empty<double>();
    [ObservableProperty] private double _memoryMin;
    [ObservableProperty] private double _memoryAvg;
    [ObservableProperty] private double _memoryMax;

    // ---- Диск ----
    [ObservableProperty] private double _diskUsagePercent;
    [ObservableProperty] private string _diskTotalText = "—";
    [ObservableProperty] private string _diskUsedText = "—";
    [ObservableProperty] private string _diskFreeText = "—";
    [ObservableProperty] private string _diskReadText = "—";
    [ObservableProperty] private string _diskWriteText = "—";
    [ObservableProperty] private string _diskReadPeak = "—";
    [ObservableProperty] private string _diskReadAvg = "—";
    [ObservableProperty] private string _diskWritePeak = "—";
    [ObservableProperty] private string _diskWriteAvg = "—";
    [ObservableProperty] private double _diskChartMax = MinDiskScale;
    [ObservableProperty] private IReadOnlyList<double> _diskReadHistory = Array.Empty<double>();
    [ObservableProperty] private IReadOnlyList<double> _diskWriteHistory = Array.Empty<double>();

    // ---- Мережа ----
    [ObservableProperty] private string _netRecvText = "—";
    [ObservableProperty] private string _netSentText = "—";
    [ObservableProperty] private string _netRecvPeak = "—";
    [ObservableProperty] private string _netRecvAvg = "—";
    [ObservableProperty] private string _netRecvSession = "—";
    [ObservableProperty] private string _netSentPeak = "—";
    [ObservableProperty] private string _netSentAvg = "—";
    [ObservableProperty] private string _netSentSession = "—";
    [ObservableProperty] private double _netChartMax = MinNetScale;
    [ObservableProperty] private IReadOnlyList<double> _netRecvHistory = Array.Empty<double>();
    [ObservableProperty] private IReadOnlyList<double> _netSentHistory = Array.Empty<double>();

    // ---- Керування та рядок стану ----
    [ObservableProperty] private bool _isPaused;
    [ObservableProperty] private string _pauseButtonText = "Пауза";
    [ObservableProperty] private string _statusText = "";
    [ObservableProperty] private string _statusMessage = "";
    [ObservableProperty] private string _lastUpdate = "—";

    public MainViewModel(
        ISystemMonitorService monitor,
        ProcessesViewModel processes,
        SettingsViewModel settings,
        SensorsViewModel sensors,
        DiskHealthViewModel diskHealth)
    {
        _monitor = monitor;
        Processes = processes;
        Settings = settings;
        Sensors = sensors;
        DiskHealth = diskHealth;

        var os = OperatingSystem.IsWindows() ? "Windows"
               : OperatingSystem.IsMacOS()   ? "macOS"
               : OperatingSystem.IsLinux()   ? "Linux" : "OS";
        SystemInfo = $"{os} · {RuntimeInformation.OSArchitecture} · .NET {Environment.Version.Major}";

        _timer = new DispatcherTimer();
        _timer.Tick += (_, _) => Refresh();

        Settings.Changed += (_, _) => ApplySettings();
        ApplySettings();

        _timer.Start();
        Refresh();
    }

    private string LiveText() => $"Live · оновлення кожні {Settings.IntervalSeconds} с";

    /// <summary>Застосовує налаштування: інтервал таймера та розмір таблиці процесів.</summary>
    private void ApplySettings()
    {
        _timer.Interval = TimeSpan.FromSeconds(Settings.IntervalSeconds);
        Processes.MaxRows = Settings.MaxProcessRows;
        if (!IsPaused) StatusText = LiveText();
    }

    partial void OnIsPausedChanged(bool value)
    {
        PauseButtonText = value ? "Продовжити" : "Пауза";
        StatusText = value ? "Пауза" : LiveText();
    }

    [RelayCommand]
    private void ShowTab(AppTab tab)
    {
        CurrentTab = tab;

        // При відкритті вкладки одразу оновлюємо її дані, не чекаючи тіку таймера.
        switch (tab)
        {
            case AppTab.Processes:
                _ = Processes.RefreshAsync();
                break;
            case AppTab.Battery:
                Sensors.RequestBatteryRefresh();
                _ = Sensors.RefreshAsync();
                break;
            case AppTab.DiskHealth:
                _ = DiskHealth.RefreshAsync();
                break;
        }
    }

    [RelayCommand]
    private void TogglePause()
    {
        IsPaused = !IsPaused;
        if (IsPaused)
        {
            _timer.Stop();
        }
        else
        {
            _timer.Start();
            Refresh();
        }
    }

    /// <summary>Зберігає історію вимірів у CSV у теці «Документи».</summary>
    [RelayCommand]
    private void Export()
    {
        if (_log.Count == 0)
        {
            StatusMessage = "Немає даних для експорту";
            return;
        }

        try
        {
            var inv = CultureInfo.InvariantCulture;
            var dir = Environment.GetFolderPath(Environment.SpecialFolder.MyDocuments);
            var path = Path.Combine(dir, $"SystemMonitor_{DateTime.Now:yyyyMMdd_HHmmss}.csv");

            var sb = new StringBuilder(
                "timestamp,cpu_percent,ram_percent,disk_read_bps,disk_write_bps,net_sent_bps,net_recv_bps,cpu_temp_c,battery_percent\n");

            foreach (var e in _log)
            {
                sb.Append(e.Time.ToString("yyyy-MM-dd HH:mm:ss", inv)).Append(',')
                  .Append(e.Cpu.ToString("F1", inv)).Append(',')
                  .Append(e.Ram.ToString("F1", inv)).Append(',')
                  .Append(e.DiskRead.ToString("F0", inv)).Append(',')
                  .Append(e.DiskWrite.ToString("F0", inv)).Append(',')
                  .Append(e.NetSent.ToString("F0", inv)).Append(',')
                  .Append(e.NetRecv.ToString("F0", inv)).Append(',')
                  .Append(e.CpuTemp?.ToString("F1", inv)).Append(',')
                  .Append(e.Battery?.ToString("F0", inv)).Append('\n');
            }

            File.WriteAllText(path, sb.ToString(), new UTF8Encoding(true));
            StatusMessage = $"Збережено: {Path.GetFileName(path)} (Документи)";
        }
        catch (Exception ex)
        {
            StatusMessage = $"Помилка експорту: {ex.Message}";
        }
    }

    private void Refresh()
    {
        // ---- CPU ----
        var cpu = _monitor.GetCpuMetrics();
        CpuUsage = cpu.UsagePercent;
        CpuCores = cpu.LogicalCoreCount;
        CpuHistory = _cpuSeries.Add(cpu.UsagePercent);
        CpuMin = _cpuSeries.Min; CpuAvg = _cpuSeries.Average; CpuMax = _cpuSeries.Max;

        // ---- RAM ----
        var ram = _monitor.GetMemoryMetrics();
        MemoryUsage = ram.UsagePercent;
        MemoryDetails = $"{Formatters.Bytes(ram.UsedBytes)} / {Formatters.Bytes(ram.TotalBytes)}";
        MemoryHistory = _memorySeries.Add(ram.UsagePercent);
        MemoryMin = _memorySeries.Min; MemoryAvg = _memorySeries.Average; MemoryMax = _memorySeries.Max;

        // ---- Диск ----
        var disk = _monitor.GetDiskMetrics();
        DiskUsagePercent = disk.UsagePercent;
        DiskTotalText = Formatters.Bytes(disk.TotalBytes);
        DiskUsedText = Formatters.Bytes(disk.UsedBytes);
        DiskFreeText = Formatters.Bytes(disk.FreeBytes);
        DiskReadText = Formatters.Speed(disk.ReadBytesPerSecond);
        DiskWriteText = Formatters.Speed(disk.WriteBytesPerSecond);
        DiskReadHistory = _diskReadSeries.Add(disk.ReadBytesPerSecond);
        DiskWriteHistory = _diskWriteSeries.Add(disk.WriteBytesPerSecond);
        DiskReadPeak = Formatters.Speed(_diskReadSeries.Max);
        DiskReadAvg = Formatters.Speed(_diskReadSeries.Average);
        DiskWritePeak = Formatters.Speed(_diskWriteSeries.Max);
        DiskWriteAvg = Formatters.Speed(_diskWriteSeries.Average);
        DiskChartMax = Math.Max(MinDiskScale, Math.Max(_diskReadSeries.Max, _diskWriteSeries.Max) * 1.25);

        // ---- Мережа ----
        var net = _monitor.GetNetworkMetrics();
        double interval = _timer.Interval.TotalSeconds;
        _netRecvTotal += net.ReceivedBytesPerSecond * interval;
        _netSentTotal += net.SentBytesPerSecond * interval;

        NetRecvText = Formatters.Speed(net.ReceivedBytesPerSecond);
        NetSentText = Formatters.Speed(net.SentBytesPerSecond);
        NetRecvHistory = _netRecvSeries.Add(net.ReceivedBytesPerSecond);
        NetSentHistory = _netSentSeries.Add(net.SentBytesPerSecond);
        NetRecvPeak = Formatters.Speed(_netRecvSeries.Max);
        NetRecvAvg = Formatters.Speed(_netRecvSeries.Average);
        NetRecvSession = Formatters.Bytes(_netRecvTotal);
        NetSentPeak = Formatters.Speed(_netSentSeries.Max);
        NetSentAvg = Formatters.Speed(_netSentSeries.Average);
        NetSentSession = Formatters.Bytes(_netSentTotal);
        NetChartMax = Math.Max(MinNetScale, Math.Max(_netRecvSeries.Max, _netSentSeries.Max) * 1.25);

        // ---- Журнал для експорту ----
        _log.Add(new LogEntry(DateTime.Now, cpu.UsagePercent, ram.UsagePercent,
            disk.ReadBytesPerSecond, disk.WriteBytesPerSecond,
            net.SentBytesPerSecond, net.ReceivedBytesPerSecond,
            Sensors.LatestCpuTemp, Sensors.LatestBatteryPercent));
        if (_log.Count > MaxLogLength) _log.RemoveAt(0);

        LastUpdate = DateTime.Now.ToString("HH:mm:ss");

        // ---- Повільні джерела: у фоні, з захистом від накладання ----
        _ = Sensors.RefreshAsync();                       // температура щотіку, батарея рідше
        if (IsProcessesTab) _ = Processes.RefreshAsync(); // лише коли вкладка відкрита
        if (IsDiskHealthTab) DiskHealth.RefreshIfStale(); // раз на хвилину
    }
}
