#!/usr/bin/env bash
# Запускати з папки SystemMonitor (де SystemMonitor.sln):  bash update-ui.sh
set -e
[ -f SystemMonitor.sln ] || { echo "Помилка: запустіть у папці SystemMonitor (де є SystemMonitor.sln)."; exit 1; }
APP=src/SystemMonitor.App

# ---------- ViewModel: пауза, експорт CSV, статистика, статус ----------
cat > $APP/ViewModels/MainViewModel.cs <<'EOF'
using System.Globalization;
using System.Runtime.InteropServices;
using System.Text;
using Avalonia.Threading;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using SystemMonitor.Core.Services;

namespace SystemMonitor.App.ViewModels;

/// <summary>Опитує ISystemMonitorService щосекунди та віддає дані у View.</summary>
public partial class MainViewModel : ViewModelBase
{
    private const int HistoryLength = 60;   // точок на графіку (секунд)
    private const int MaxLogLength = 3600;  // скільки секунд тримати для експорту (1 година)

    private readonly ISystemMonitorService _monitor;
    private readonly DispatcherTimer _timer;
    private readonly List<double> _cpuSamples = new();
    private readonly List<double> _memorySamples = new();
    private readonly List<(DateTime Time, double Cpu, double Ram)> _log = new();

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

    /// <summary>Коротка інформація про систему для рядка стану.</summary>
    public string SystemInfo { get; }

    public MainViewModel(ISystemMonitorService monitor)
    {
        _monitor = monitor;

        var os = OperatingSystem.IsWindows() ? "Windows"
               : OperatingSystem.IsMacOS()   ? "macOS"
               : OperatingSystem.IsLinux()   ? "Linux" : "OS";
        SystemInfo = $"{os} · {RuntimeInformation.OSArchitecture} · .NET {Environment.Version.Major}";

        _timer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(1) };
        _timer.Tick += (_, _) => Refresh();
        _timer.Start();

        Refresh();
    }

    /// <summary>Синхронізує підписи, коли змінюється стан паузи.</summary>
    partial void OnIsPausedChanged(bool value)
    {
        PauseButtonText = value ? "Продовжити" : "Пауза";
        StatusText = value ? "Пауза" : "Live · оновлення щосекунди";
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

# ---------- Вікно ----------
cat > $APP/Views/MainWindow.axaml <<'EOF'
<Window xmlns="https://github.com/avaloniaui"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        xmlns:vm="using:SystemMonitor.App.ViewModels"
        xmlns:controls="using:SystemMonitor.App.Controls"
        x:Class="SystemMonitor.App.Views.MainWindow"
        x:DataType="vm:MainViewModel"
        Title="System Monitor"
        Width="980" Height="640" MinWidth="820" MinHeight="600"
        FontFamily="Inter, SF Pro Display, Segoe UI, Helvetica Neue, sans-serif">

  <Window.Background>
    <ImageBrush Source="avares://SystemMonitor.App/Assets/background.jpg" Stretch="UniformToFill"/>
  </Window.Background>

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

    <!-- Активна кнопка (вкладка «Огляд», увімкнена «Пауза») -->
    <Style Selector="Button.btn.active /template/ ContentPresenter#PART_ContentPresenter">
      <Setter Property="Background" Value="#2B2A33"/>
      <Setter Property="BorderBrush" Value="#2B2A33"/>
      <Setter Property="Foreground" Value="#FFFFFF"/>
    </Style>
    <Style Selector="Button.btn.active:pointerover /template/ ContentPresenter#PART_ContentPresenter">
      <Setter Property="Background" Value="#3D3B47"/>
      <Setter Property="Foreground" Value="#FFFFFF"/>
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
        <TextBlock Classes="subtitle" Text="Моніторинг системних ресурсів · історія за останні 60 секунд"/>
      </StackPanel>

      <StackPanel Grid.Column="1" Orientation="Horizontal" Spacing="8" VerticalAlignment="Center">
        <Button Classes="btn" Classes.active="{Binding IsPaused}"
                Content="{Binding PauseButtonText}" Command="{Binding TogglePauseCommand}"/>
        <Button Classes="btn" Content="Експорт CSV" Command="{Binding ExportCommand}"/>
        <Button Classes="btn" Content="Налаштування" ToolTip.Tip="Незабаром"/>
      </StackPanel>
    </Grid>

    <!-- ===== Навігація (заглушки) ===== -->
    <StackPanel Grid.Row="1" Orientation="Horizontal" Spacing="8" Margin="0,22,0,20">
      <Button Classes="btn active" Content="Огляд"/>
      <Button Classes="btn" Content="Диск" ToolTip.Tip="Незабаром"/>
      <Button Classes="btn" Content="Мережа" ToolTip.Tip="Незабаром"/>
      <Button Classes="btn" Content="Процеси" ToolTip.Tip="Незабаром"/>
    </StackPanel>

    <!-- ===== Картки ===== -->
    <Grid Grid.Row="2" ColumnDefinitions="*,*" ColumnSpacing="20" VerticalAlignment="Top">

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

echo "Оновлено. Збірка..."
dotnet build && dotnet run --project $APP
