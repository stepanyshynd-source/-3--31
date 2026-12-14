#!/usr/bin/env bash
# Запускати з папки SystemMonitor (де SystemMonitor.sln):  bash add-processes.sh
set -e
[ -f SystemMonitor.sln ] || { echo "Помилка: запустіть у папці SystemMonitor (де є SystemMonitor.sln)."; exit 1; }
CORE=src/SystemMonitor.Core
APP=src/SystemMonitor.App

# =================== CORE ===================
cat > $CORE/Models/ProcessInfo.cs <<'EOF'
namespace SystemMonitor.Core.Models;

/// <summary>Знімок одного процесу.</summary>
/// <param name="Pid">Ідентифікатор процесу.</param>
/// <param name="Name">Назва процесу.</param>
/// <param name="CpuPercent">Частка завантаження всього CPU, 0–100 (як у Диспетчері завдань Windows).</param>
/// <param name="MemoryBytes">Резидентна пам'ять (working set), байти.</param>
public sealed record ProcessInfo(int Pid, string Name, double CpuPercent, long MemoryBytes);
EOF

cat > $CORE/Services/IProcessMonitorService.cs <<'EOF'
using SystemMonitor.Core.Models;

namespace SystemMonitor.Core.Services;

/// <summary>
/// Кросплатформова абстракція списку процесів. Реалізація stateful:
/// % CPU рахується за різницею часу процесора між двома викликами.
/// </summary>
public interface IProcessMonitorService
{
    /// <summary>Повертає поточний список процесів. Метод важкий — викликати поза UI-потоком.</summary>
    IReadOnlyList<ProcessInfo> GetProcesses();
}
EOF

cat > $CORE/Services/ProcessMonitorService.cs <<'EOF'
using System.Diagnostics;
using SystemMonitor.Core.Models;

namespace SystemMonitor.Core.Services;

/// <summary>
/// Список процесів через System.Diagnostics.Process — працює однаково на Windows, Linux і macOS.
/// % CPU = Δ(TotalProcessorTime) / Δ(реальний час) / кількість ядер.
/// </summary>
public sealed class ProcessMonitorService : IProcessMonitorService
{
    // PID → (накопичений час CPU, мітка часу виміру)
    private readonly Dictionary<int, (TimeSpan Cpu, long Stamp)> _previous = new();

    public IReadOnlyList<ProcessInfo> GetProcesses()
    {
        long now = Stopwatch.GetTimestamp();
        var result = new List<ProcessInfo>();
        var seen = new HashSet<int>();

        foreach (var process in Process.GetProcesses())
        {
            using var p = process;
            try
            {
                int pid = p.Id;
                string name = p.ProcessName;

                // Пам'ять і час CPU читаємо окремо: до системних процесів доступ може бути заборонений.
                long memory = 0;
                try { memory = p.WorkingSet64; } catch { /* немає доступу */ }

                double cpuPercent = 0;
                try
                {
                    TimeSpan total = p.TotalProcessorTime;
                    if (_previous.TryGetValue(pid, out var prev))
                    {
                        double elapsed = (now - prev.Stamp) / (double)Stopwatch.Frequency;
                        if (elapsed > 0)
                        {
                            cpuPercent = (total - prev.Cpu).TotalSeconds / elapsed
                                         / Environment.ProcessorCount * 100.0;
                        }
                    }
                    _previous[pid] = (total, now);
                    seen.Add(pid);
                }
                catch { /* немає доступу або процес завершився */ }

                result.Add(new ProcessInfo(pid, name, Math.Clamp(cpuPercent, 0, 100), memory));
            }
            catch
            {
                // Процес завершився під час читання — пропускаємо.
            }
        }

        // Прибираємо завершені процеси зі словника, щоб він не ріс.
        foreach (var pid in _previous.Keys.Where(k => !seen.Contains(k)).ToList())
            _previous.Remove(pid);

        return result;
    }
}
EOF

# =================== APP ===================
cat > $APP/ViewModels/ProcessRow.cs <<'EOF'
namespace SystemMonitor.App.ViewModels;

/// <summary>Рядок таблиці процесів (вже відформатовані значення для показу).</summary>
public sealed record ProcessRow(string Name, int Pid, string Cpu, string Memory);
EOF

cat > $APP/ViewModels/ProcessesViewModel.cs <<'EOF'
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using SystemMonitor.Core.Models;
using SystemMonitor.Core.Services;

namespace SystemMonitor.App.ViewModels;

/// <summary>Вкладка «Процеси»: оновлення списку, пошук і сортування.</summary>
public partial class ProcessesViewModel : ViewModelBase
{
    private const int MaxRows = 100; // скільки рядків показувати

    private enum SortKey { Cpu, Memory, Name, Pid }

    private readonly IProcessMonitorService _service;
    private IReadOnlyList<ProcessInfo> _all = Array.Empty<ProcessInfo>();
    private SortKey _sortKey = SortKey.Cpu;
    private bool _descending = true;
    private bool _busy;
    private bool _loaded;

    [ObservableProperty] private string _searchText = "";
    [ObservableProperty] private IReadOnlyList<ProcessRow> _rows = Array.Empty<ProcessRow>();
    [ObservableProperty] private bool _hasRows;
    [ObservableProperty] private string _emptyText = "Завантаження…";
    [ObservableProperty] private string _countText = "";
    [ObservableProperty] private string _nameHeader = "";
    [ObservableProperty] private string _pidHeader = "";
    [ObservableProperty] private string _cpuHeader = "";
    [ObservableProperty] private string _memoryHeader = "";

    public ProcessesViewModel(IProcessMonitorService service)
    {
        _service = service;
        UpdateHeaders();
    }

    /// <summary>Читає процеси у фоновому потоці (щоб не гальмувати UI) і оновлює таблицю.</summary>
    public async Task RefreshAsync()
    {
        if (_busy) return; // попереднє оновлення ще триває
        _busy = true;
        try
        {
            _all = await Task.Run(() => _service.GetProcesses());
            _loaded = true;
            ApplyView(); // після await ми знову в UI-потоці
        }
        catch (Exception ex)
        {
            EmptyText = $"Помилка читання процесів: {ex.Message}";
        }
        finally
        {
            _busy = false;
        }
    }

    // Пошук застосовується миттєво, без очікування наступного тіку таймера.
    partial void OnSearchTextChanged(string value) => ApplyView();

    /// <summary>Клік по заголовку: той самий стовпець → змінити напрям, інший → обрати його.</summary>
    [RelayCommand]
    private void Sort(string key)
    {
        var newKey = Enum.Parse<SortKey>(key);
        if (newKey == _sortKey)
        {
            _descending = !_descending;
        }
        else
        {
            _sortKey = newKey;
            _descending = newKey is SortKey.Cpu or SortKey.Memory; // числа — від більшого, текст і PID — від меншого
        }

        UpdateHeaders();
        ApplyView();
    }

    private void ApplyView()
    {
        if (!_loaded) return;

        IEnumerable<ProcessInfo> query = _all;

        var search = SearchText?.Trim();
        if (!string.IsNullOrEmpty(search))
        {
            query = query.Where(p =>
                p.Name.Contains(search, StringComparison.OrdinalIgnoreCase) ||
                p.Pid.ToString().Contains(search));
        }

        IOrderedEnumerable<ProcessInfo> ordered = _sortKey switch
        {
            SortKey.Name => _descending
                ? query.OrderByDescending(p => p.Name, StringComparer.OrdinalIgnoreCase)
                : query.OrderBy(p => p.Name, StringComparer.OrdinalIgnoreCase),
            SortKey.Pid => _descending
                ? query.OrderByDescending(p => p.Pid)
                : query.OrderBy(p => p.Pid),
            SortKey.Memory => _descending
                ? query.OrderByDescending(p => p.MemoryBytes)
                : query.OrderBy(p => p.MemoryBytes),
            _ => _descending
                ? query.OrderByDescending(p => p.CpuPercent).ThenByDescending(p => p.MemoryBytes)
                : query.OrderBy(p => p.CpuPercent).ThenBy(p => p.MemoryBytes),
        };

        var matched = ordered.ToList();
        Rows = matched.Take(MaxRows)
                      .Select(p => new ProcessRow(p.Name, p.Pid, $"{p.CpuPercent:F1} %", FormatMemory(p.MemoryBytes)))
                      .ToList();

        HasRows = Rows.Count > 0;
        EmptyText = "Нічого не знайдено";
        CountText = matched.Count > MaxRows
            ? $"Показано {Rows.Count} з {matched.Count}"
            : $"Процесів: {matched.Count}";
    }

    private void UpdateHeaders()
    {
        string Arrow(SortKey k) => _sortKey == k ? (_descending ? " ▼" : " ▲") : "";

        NameHeader = "ПРОЦЕС" + Arrow(SortKey.Name);
        PidHeader = "PID" + Arrow(SortKey.Pid);
        CpuHeader = "CPU" + Arrow(SortKey.Cpu);
        MemoryHeader = "ПАМ'ЯТЬ" + Arrow(SortKey.Memory);
    }

    private static string FormatMemory(long bytes)
    {
        double mb = bytes / 1024.0 / 1024.0;
        return mb >= 1024 ? $"{mb / 1024:F1} ГБ" : $"{mb:F0} МБ";
    }
}
EOF

cat > $APP/ViewModels/MainViewModel.cs <<'EOF'
using System.Globalization;
using System.Runtime.InteropServices;
using System.Text;
using Avalonia.Threading;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using SystemMonitor.Core.Services;

namespace SystemMonitor.App.ViewModels;

/// <summary>Головна ViewModel: опитує ISystemMonitorService щосекунди, керує вкладками й паузою.</summary>
public partial class MainViewModel : ViewModelBase
{
    private const int HistoryLength = 60;   // точок на графіку (секунд)
    private const int MaxLogLength = 3600;  // скільки секунд тримати для експорту (1 година)

    private readonly ISystemMonitorService _monitor;
    private readonly DispatcherTimer _timer;
    private readonly List<double> _cpuSamples = new();
    private readonly List<double> _memorySamples = new();
    private readonly List<(DateTime Time, double Cpu, double Ram)> _log = new();

    // ---- Вкладки ----
    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(IsProcessesTab))]
    private bool _isOverviewTab = true;

    public bool IsProcessesTab => !IsOverviewTab;

    /// <summary>ViewModel вкладки «Процеси».</summary>
    public ProcessesViewModel Processes { get; }

    // ---- Основні метрики ----
    [ObservableProperty] private double _cpuUsage;
    [ObservableProperty] private int _cpuCores;
    [ObservableProperty] private double _memoryUsage;
    [ObservableProperty] private string _memoryDetails = "—";
    [ObservableProperty] private IReadOnlyList<double> _cpuHistory = Array.Empty<double>();
    [ObservableProperty] private IReadOnlyList<double> _memoryHistory = Array.Empty<double>();

    // ---- Статистика за вікно графіка ----
    [ObservableProperty] private double _cpuMin;
    [ObservableProperty] private double _cpuAvg;
    [ObservableProperty] private double _cpuMax;
    [ObservableProperty] private double _memoryMin;
    [ObservableProperty] private double _memoryAvg;
    [ObservableProperty] private double _memoryMax;

    // ---- Керування та рядок стану ----
    [ObservableProperty] private bool _isPaused;
    [ObservableProperty] private string _pauseButtonText = "Пауза";
    [ObservableProperty] private string _statusText = "Live · оновлення щосекунди";
    [ObservableProperty] private string _statusMessage = "";
    [ObservableProperty] private string _lastUpdate = "—";

    public string SystemInfo { get; }

    public MainViewModel(ISystemMonitorService monitor, ProcessesViewModel processes)
    {
        _monitor = monitor;
        Processes = processes;

        var os = OperatingSystem.IsWindows() ? "Windows"
               : OperatingSystem.IsMacOS()   ? "macOS"
               : OperatingSystem.IsLinux()   ? "Linux" : "OS";
        SystemInfo = $"{os} · {RuntimeInformation.OSArchitecture} · .NET {Environment.Version.Major}";

        _timer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(1) };
        _timer.Tick += (_, _) => Refresh();
        _timer.Start();

        Refresh();
    }

    partial void OnIsPausedChanged(bool value)
    {
        PauseButtonText = value ? "Продовжити" : "Пауза";
        StatusText = value ? "Пауза" : "Live · оновлення щосекунди";
    }

    [RelayCommand]
    private void ShowOverview() => IsOverviewTab = true;

    [RelayCommand]
    private void ShowProcesses()
    {
        IsOverviewTab = false;
        _ = Processes.RefreshAsync(); // одразу заповнюємо таблицю, не чекаючи тіку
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

            var sb = new StringBuilder("timestamp,cpu_percent,ram_percent\n");
            foreach (var (time, cpu, ram) in _log)
                sb.Append(time.ToString("yyyy-MM-dd HH:mm:ss", inv)).Append(',')
                  .Append(cpu.ToString("F1", inv)).Append(',')
                  .Append(ram.ToString("F1", inv)).Append('\n');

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
        var cpu = _monitor.GetCpuMetrics();
        CpuUsage = cpu.UsagePercent;
        CpuCores = cpu.LogicalCoreCount;
        CpuHistory = AddSample(_cpuSamples, cpu.UsagePercent);
        (CpuMin, CpuAvg, CpuMax) = Stats(_cpuSamples);

        var ram = _monitor.GetMemoryMetrics();
        MemoryUsage = ram.UsagePercent;
        MemoryDetails = $"{ToGb(ram.UsedBytes):F1} / {ToGb(ram.TotalBytes):F1} ГБ";
        MemoryHistory = AddSample(_memorySamples, ram.UsagePercent);
        (MemoryMin, MemoryAvg, MemoryMax) = Stats(_memorySamples);

        _log.Add((DateTime.Now, cpu.UsagePercent, ram.UsagePercent));
        if (_log.Count > MaxLogLength) _log.RemoveAt(0);

        LastUpdate = DateTime.Now.ToString("HH:mm:ss");

        // Список процесів оновлюємо лише коли вкладка відкрита — це економить ресурси.
        if (IsProcessesTab) _ = Processes.RefreshAsync();
    }

    private static double[] AddSample(List<double> samples, double value)
    {
        samples.Add(value);
        if (samples.Count > HistoryLength) samples.RemoveAt(0);
        return samples.ToArray();
    }

    private static (double Min, double Avg, double Max) Stats(List<double> s) =>
        (s.Min(), s.Average(), s.Max());

    private static double ToGb(long bytes) => bytes / 1024.0 / 1024.0 / 1024.0;
}
EOF

cat > $APP/App.axaml.cs <<'EOF'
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
        services.AddSingleton<IProcessMonitorService, ProcessMonitorService>();
        services.AddSingleton<ProcessesViewModel>();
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

cat > $APP/Views/MainWindow.axaml <<'EOF'
<Window xmlns="https://github.com/avaloniaui"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        xmlns:vm="using:SystemMonitor.App.ViewModels"
        xmlns:controls="using:SystemMonitor.App.Controls"
        x:Class="SystemMonitor.App.Views.MainWindow"
        x:DataType="vm:MainViewModel"
        Title="System Monitor"
        Width="1000" Height="720" MinWidth="820" MinHeight="620"
        FontFamily="Inter, SF Pro Display, Segoe UI, Helvetica Neue, sans-serif">

  <Window.Background>
    <ImageBrush Source="avares://SystemMonitor.App/Assets/background.jpg" Stretch="UniformToFill"/>
  </Window.Background>

  <!-- Кольори поля пошуку (перевизначення ресурсів Fluent) -->
  <Window.Resources>
    <SolidColorBrush x:Key="TextControlBackground" Color="#CCFFFFFF"/>
    <SolidColorBrush x:Key="TextControlBackgroundPointerOver" Color="#E6FFFFFF"/>
    <SolidColorBrush x:Key="TextControlBackgroundFocused" Color="#FFFFFFFF"/>
    <SolidColorBrush x:Key="TextControlBorderBrush" Color="#E6DECF"/>
    <SolidColorBrush x:Key="TextControlBorderBrushPointerOver" Color="#D6CBB8"/>
    <SolidColorBrush x:Key="TextControlBorderBrushFocused" Color="#6A9FA0"/>
    <SolidColorBrush x:Key="TextControlForeground" Color="#2B2A33"/>
    <SolidColorBrush x:Key="TextControlForegroundPointerOver" Color="#2B2A33"/>
    <SolidColorBrush x:Key="TextControlForegroundFocused" Color="#2B2A33"/>
    <SolidColorBrush x:Key="TextControlPlaceholderForeground" Color="#A19B90"/>
  </Window.Resources>

  <Window.Styles>
    <!-- ===== Картки ===== -->
    <Style Selector="Border.card">
      <Setter Property="Background" Value="#D9FCFAF5"/>
      <Setter Property="BorderBrush" Value="#B3FFFFFF"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="CornerRadius" Value="20"/>
      <Setter Property="Padding" Value="24,22"/>
      <Setter Property="BoxShadow" Value="0 10 32 0 #16403A30"/>
    </Style>
    <Style Selector="Border.footer">
      <Setter Property="Padding" Value="20,12"/>
      <Setter Property="CornerRadius" Value="14"/>
    </Style>

    <!-- ===== Типографіка ===== -->
    <Style Selector="TextBlock.title">
      <Setter Property="Foreground" Value="#2B2A33"/>
      <Setter Property="FontSize" Value="26"/>
      <Setter Property="FontWeight" Value="Medium"/>
    </Style>
    <Style Selector="TextBlock.subtitle">
      <Setter Property="Foreground" Value="#8C867C"/>
      <Setter Property="FontSize" Value="13"/>
    </Style>
    <Style Selector="TextBlock.caption">
      <Setter Property="Foreground" Value="#8C867C"/>
      <Setter Property="FontSize" Value="12"/>
      <Setter Property="FontWeight" Value="Medium"/>
      <Setter Property="LetterSpacing" Value="1.2"/>
    </Style>
    <Style Selector="TextBlock.value">
      <Setter Property="Foreground" Value="#2B2A33"/>
      <Setter Property="FontSize" Value="46"/>
      <Setter Property="FontWeight" Value="Light"/>
    </Style>
    <Style Selector="TextBlock.statLabel">
      <Setter Property="Foreground" Value="#A19B90"/>
      <Setter Property="FontSize" Value="11"/>
      <Setter Property="LetterSpacing" Value="1"/>
    </Style>
    <Style Selector="TextBlock.statValue">
      <Setter Property="Foreground" Value="#2B2A33"/>
      <Setter Property="FontSize" Value="15"/>
      <Setter Property="FontWeight" Value="Medium"/>
    </Style>
    <Style Selector="TextBlock.footerText">
      <Setter Property="Foreground" Value="#6F6A61"/>
      <Setter Property="FontSize" Value="12"/>
    </Style>
    <Style Selector="TextBlock.cell">
      <Setter Property="Foreground" Value="#2B2A33"/>
      <Setter Property="FontSize" Value="13"/>
      <Setter Property="VerticalAlignment" Value="Center"/>
    </Style>
    <Style Selector="TextBlock.cellMuted">
      <Setter Property="Foreground" Value="#8C867C"/>
      <Setter Property="FontSize" Value="13"/>
      <Setter Property="VerticalAlignment" Value="Center"/>
    </Style>

    <!-- ===== Чіп ===== -->
    <Style Selector="Border.chip">
      <Setter Property="Background" Value="#F1EBE0"/>
      <Setter Property="CornerRadius" Value="8"/>
      <Setter Property="Padding" Value="12,6"/>
      <Setter Property="VerticalAlignment" Value="Center"/>
    </Style>
    <Style Selector="Border.chip TextBlock">
      <Setter Property="Foreground" Value="#5A5650"/>
      <Setter Property="FontSize" Value="12"/>
    </Style>

    <!-- ===== Кнопки: закруглені квадрати ===== -->
    <Style Selector="Button.btn">
      <Setter Property="Background" Value="#B3FFFFFF"/>
      <Setter Property="Foreground" Value="#5A5650"/>
      <Setter Property="BorderBrush" Value="#CCE6DECF"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="CornerRadius" Value="10"/>
      <Setter Property="Padding" Value="18,10"/>
      <Setter Property="FontSize" Value="13"/>
      <Setter Property="FontWeight" Value="Medium"/>
    </Style>
    <Style Selector="Button.btn:pointerover /template/ ContentPresenter#PART_ContentPresenter">
      <Setter Property="Background" Value="#F7FFFFFF"/>
      <Setter Property="BorderBrush" Value="#DDD2BF"/>
      <Setter Property="Foreground" Value="#2B2A33"/>
    </Style>
    <Style Selector="Button.btn:pressed /template/ ContentPresenter#PART_ContentPresenter">
      <Setter Property="Background" Value="#F1EBE0"/>
    </Style>
    <Style Selector="Button.btn.active /template/ ContentPresenter#PART_ContentPresenter">
      <Setter Property="Background" Value="#2B2A33"/>
      <Setter Property="BorderBrush" Value="#2B2A33"/>
      <Setter Property="Foreground" Value="#FFFFFF"/>
    </Style>
    <Style Selector="Button.btn.active:pointerover /template/ ContentPresenter#PART_ContentPresenter">
      <Setter Property="Background" Value="#3D3B47"/>
      <Setter Property="Foreground" Value="#FFFFFF"/>
    </Style>

    <!-- ===== Заголовки таблиці (клікабельні) ===== -->
    <Style Selector="Button.th">
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="BorderThickness" Value="0"/>
      <Setter Property="Padding" Value="0,4"/>
      <Setter Property="Foreground" Value="#8C867C"/>
      <Setter Property="FontSize" Value="11"/>
      <Setter Property="FontWeight" Value="Medium"/>
      <Setter Property="HorizontalAlignment" Value="Stretch"/>
    </Style>
    <Style Selector="Button.th:pointerover /template/ ContentPresenter#PART_ContentPresenter">
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="Foreground" Value="#2B2A33"/>
    </Style>
    <Style Selector="Button.th:pressed /template/ ContentPresenter#PART_ContentPresenter">
      <Setter Property="Background" Value="Transparent"/>
    </Style>

    <!-- ===== Рядок таблиці ===== -->
    <Style Selector="Border.row">
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="CornerRadius" Value="8"/>
      <Setter Property="Padding" Value="12,9"/>
    </Style>
    <Style Selector="Border.row:pointerover">
      <Setter Property="Background" Value="#80FFFFFF"/>
    </Style>

    <!-- ===== Індикатор стану ===== -->
    <Style Selector="Ellipse.dot">
      <Setter Property="Width" Value="8"/>
      <Setter Property="Height" Value="8"/>
      <Setter Property="Fill" Value="#6FBF8E"/>
      <Setter Property="VerticalAlignment" Value="Center"/>
    </Style>
    <Style Selector="Ellipse.dot.paused">
      <Setter Property="Fill" Value="#D2A24C"/>
    </Style>
  </Window.Styles>

  <Grid Margin="28" RowDefinitions="Auto,Auto,*,Auto">

    <!-- ===== Шапка ===== -->
    <Grid Grid.Row="0" ColumnDefinitions="*,Auto">
      <StackPanel Grid.Column="0" Spacing="2">
        <TextBlock Classes="title" Text="System Monitor"/>
        <TextBlock Classes="subtitle" Text="Моніторинг системних ресурсів в реальному часі"/>
      </StackPanel>

      <StackPanel Grid.Column="1" Orientation="Horizontal" Spacing="8" VerticalAlignment="Center">
        <Button Classes="btn" Classes.active="{Binding IsPaused}"
                Content="{Binding PauseButtonText}" Command="{Binding TogglePauseCommand}"/>
        <Button Classes="btn" Content="Експорт CSV" Command="{Binding ExportCommand}"/>
        <Button Classes="btn" Content="Налаштування" ToolTip.Tip="Незабаром"/>
      </StackPanel>
    </Grid>

    <!-- ===== Навігація ===== -->
    <StackPanel Grid.Row="1" Orientation="Horizontal" Spacing="8" Margin="0,22,0,20">
      <Button Classes="btn" Classes.active="{Binding IsOverviewTab}"
              Content="Огляд" Command="{Binding ShowOverviewCommand}"/>
      <Button Classes="btn" Content="Диск" ToolTip.Tip="Незабаром"/>
      <Button Classes="btn" Content="Мережа" ToolTip.Tip="Незабаром"/>
      <Button Classes="btn" Classes.active="{Binding IsProcessesTab}"
              Content="Процеси" Command="{Binding ShowProcessesCommand}"/>
    </StackPanel>

    <!-- ================= ВКЛАДКА «ОГЛЯД» ================= -->
    <Grid Grid.Row="2" ColumnDefinitions="*,*" ColumnSpacing="20" VerticalAlignment="Top"
          IsVisible="{Binding IsOverviewTab}">

      <!-- CPU -->
      <Border Grid.Column="0" Classes="card">
        <Grid RowDefinitions="Auto,Auto,Auto,Auto,Auto" RowSpacing="4">
          <TextBlock Grid.Row="0" Classes="caption" Text="ПРОЦЕСОР · CPU"/>
          <TextBlock Grid.Row="1" Classes="value">
            <Run Text="{Binding CpuUsage, StringFormat='{}{0:F1}'}"/>
            <Run Text=" %" FontSize="20" Foreground="#9A948A"/>
          </TextBlock>

          <controls:SparklineChart Grid.Row="2" Height="140" Margin="0,12,0,0"
                                   Values="{Binding CpuHistory}"
                                   Stroke="#6A9FA0" Maximum="100" Capacity="60"/>

          <Border Grid.Row="3" Height="1" Background="#1F2B2A33" Margin="0,16,0,14"/>

          <Grid Grid.Row="4" ColumnDefinitions="*,*,*,Auto" ColumnSpacing="10">
            <StackPanel Grid.Column="0" Spacing="2">
              <TextBlock Classes="statLabel" Text="МІН"/>
              <TextBlock Classes="statValue" Text="{Binding CpuMin, StringFormat='{}{0:F1} %'}"/>
            </StackPanel>
            <StackPanel Grid.Column="1" Spacing="2">
              <TextBlock Classes="statLabel" Text="СЕРЕДНЄ"/>
              <TextBlock Classes="statValue" Text="{Binding CpuAvg, StringFormat='{}{0:F1} %'}"/>
            </StackPanel>
            <StackPanel Grid.Column="2" Spacing="2">
              <TextBlock Classes="statLabel" Text="МАКС"/>
              <TextBlock Classes="statValue" Text="{Binding CpuMax, StringFormat='{}{0:F1} %'}"/>
            </StackPanel>
            <Border Grid.Column="3" Classes="chip">
              <TextBlock Text="{Binding CpuCores, StringFormat='Ядер: {0}'}"/>
            </Border>
          </Grid>
        </Grid>
      </Border>

      <!-- RAM -->
      <Border Grid.Column="1" Classes="card">
        <Grid RowDefinitions="Auto,Auto,Auto,Auto,Auto" RowSpacing="4">
          <TextBlock Grid.Row="0" Classes="caption" Text="ОПЕРАТИВНА ПАМ'ЯТЬ · RAM"/>
          <TextBlock Grid.Row="1" Classes="value">
            <Run Text="{Binding MemoryUsage, StringFormat='{}{0:F1}'}"/>
            <Run Text=" %" FontSize="20" Foreground="#9A948A"/>
          </TextBlock>

          <controls:SparklineChart Grid.Row="2" Height="140" Margin="0,12,0,0"
                                   Values="{Binding MemoryHistory}"
                                   Stroke="#C08A62" Maximum="100" Capacity="60"/>

          <Border Grid.Row="3" Height="1" Background="#1F2B2A33" Margin="0,16,0,14"/>

          <Grid Grid.Row="4" ColumnDefinitions="*,*,*,Auto" ColumnSpacing="10">
            <StackPanel Grid.Column="0" Spacing="2">
              <TextBlock Classes="statLabel" Text="МІН"/>
              <TextBlock Classes="statValue" Text="{Binding MemoryMin, StringFormat='{}{0:F1} %'}"/>
            </StackPanel>
            <StackPanel Grid.Column="1" Spacing="2">
              <TextBlock Classes="statLabel" Text="СЕРЕДНЄ"/>
              <TextBlock Classes="statValue" Text="{Binding MemoryAvg, StringFormat='{}{0:F1} %'}"/>
            </StackPanel>
            <StackPanel Grid.Column="2" Spacing="2">
              <TextBlock Classes="statLabel" Text="МАКС"/>
              <TextBlock Classes="statValue" Text="{Binding MemoryMax, StringFormat='{}{0:F1} %'}"/>
            </StackPanel>
            <Border Grid.Column="3" Classes="chip">
              <TextBlock Text="{Binding MemoryDetails}"/>
            </Border>
          </Grid>
        </Grid>
      </Border>
    </Grid>

    <!-- ================= ВКЛАДКА «ПРОЦЕСИ» ================= -->
    <Border Grid.Row="2" Classes="card" IsVisible="{Binding IsProcessesTab}">
      <Grid RowDefinitions="Auto,Auto,Auto,*" RowSpacing="10">

        <!-- Пошук і лічильник -->
        <Grid Grid.Row="0" ColumnDefinitions="*,Auto" ColumnSpacing="12">
          <TextBox Grid.Column="0" HorizontalAlignment="Left" MinWidth="320"
                   CornerRadius="10" Padding="12,9"
                   PlaceholderText="Пошук за назвою або PID…"
                   Text="{Binding Processes.SearchText}"/>
          <Border Grid.Column="1" Classes="chip">
            <TextBlock Text="{Binding Processes.CountText}"/>
          </Border>
        </Grid>

        <!-- Заголовки (клік = сортування) -->
        <Grid Grid.Row="1" ColumnDefinitions="*,90,100,120" Margin="12,6,20,0">
          <Button Grid.Column="0" Classes="th" HorizontalContentAlignment="Left"
                  Content="{Binding Processes.NameHeader}"
                  Command="{Binding Processes.SortCommand}" CommandParameter="Name"/>
          <Button Grid.Column="1" Classes="th" HorizontalContentAlignment="Right"
                  Content="{Binding Processes.PidHeader}"
                  Command="{Binding Processes.SortCommand}" CommandParameter="Pid"/>
          <Button Grid.Column="2" Classes="th" HorizontalContentAlignment="Right"
                  Content="{Binding Processes.CpuHeader}"
                  Command="{Binding Processes.SortCommand}" CommandParameter="Cpu"/>
          <Button Grid.Column="3" Classes="th" HorizontalContentAlignment="Right"
                  Content="{Binding Processes.MemoryHeader}"
                  Command="{Binding Processes.SortCommand}" CommandParameter="Memory"/>
        </Grid>

        <Border Grid.Row="2" Height="1" Background="#1F2B2A33"/>

        <!-- Список -->
        <ScrollViewer Grid.Row="3">
          <Panel>
            <ItemsControl ItemsSource="{Binding Processes.Rows}" Margin="0,0,8,0">
              <ItemsControl.ItemTemplate>
                <DataTemplate x:DataType="vm:ProcessRow">
                  <Border Classes="row">
                    <Grid ColumnDefinitions="*,90,100,120">
                      <TextBlock Grid.Column="0" Classes="cell" Text="{Binding Name}"
                                 TextTrimming="CharacterEllipsis"/>
                      <TextBlock Grid.Column="1" Classes="cellMuted" Text="{Binding Pid}"
                                 HorizontalAlignment="Right"/>
                      <TextBlock Grid.Column="2" Classes="cell" Text="{Binding Cpu}"
                                 HorizontalAlignment="Right"/>
                      <TextBlock Grid.Column="3" Classes="cell" Text="{Binding Memory}"
                                 HorizontalAlignment="Right"/>
                    </Grid>
                  </Border>
                </DataTemplate>
              </ItemsControl.ItemTemplate>
            </ItemsControl>

            <TextBlock Classes="subtitle" Text="{Binding Processes.EmptyText}"
                       IsVisible="{Binding !Processes.HasRows}"
                       HorizontalAlignment="Center" Margin="0,40,0,0"/>
          </Panel>
        </ScrollViewer>
      </Grid>
    </Border>

    <!-- ===== Рядок стану ===== -->
    <Border Grid.Row="3" Classes="card footer" Margin="0,20,0,0">
      <Grid ColumnDefinitions="Auto,*,Auto">
        <StackPanel Grid.Column="0" Orientation="Horizontal" Spacing="8">
          <Ellipse Classes="dot" Classes.paused="{Binding IsPaused}"/>
          <TextBlock Classes="footerText" Text="{Binding StatusText}" VerticalAlignment="Center"/>
        </StackPanel>

        <TextBlock Grid.Column="1" Classes="footerText" Text="{Binding StatusMessage}"
                   HorizontalAlignment="Center" VerticalAlignment="Center"
                   TextTrimming="CharacterEllipsis" Margin="16,0"/>

        <StackPanel Grid.Column="2" Orientation="Horizontal" Spacing="18">
          <TextBlock Classes="footerText" Text="{Binding SystemInfo}"/>
          <TextBlock Classes="footerText" Text="{Binding LastUpdate, StringFormat='Оновлено {0}'}"/>
        </StackPanel>
      </Grid>
    </Border>

  </Grid>
</Window>
EOF

echo "Вкладку «Процеси» додано. Збірка..."
dotnet build && dotnet run --project $APP
