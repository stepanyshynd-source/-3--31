#!/usr/bin/env bash
# Запускати з папки SystemMonitor (де SystemMonitor.sln):  bash add-tests.sh
# Створює проєкт модульних тестів xUnit для SystemMonitor.Core і запускає їх.
set -e
[ -f SystemMonitor.sln ] || { echo "Помилка: запустіть у папці SystemMonitor (де є SystemMonitor.sln)."; exit 1; }
[ -f src/SystemMonitor.Core/Services/SystemMonitorServiceBase.cs ] || { echo "Спершу виконайте add-features.sh"; exit 1; }

CORE_PROJ=src/SystemMonitor.Core/SystemMonitor.Core.csproj
TESTS=tests/SystemMonitor.Tests

# ---------- Проєкт тестів ----------
if [ ! -d $TESTS ]; then
  dotnet new xunit -n SystemMonitor.Tests -o $TESTS
  rm -f $TESTS/UnitTest1.cs
  dotnet sln add $TESTS
  dotnet add $TESTS reference src/SystemMonitor.Core
fi

# Тестам потрібен доступ до internal-класів Core (CpuTickCalculator, RateCounter)
grep -q 'InternalsVisibleTo' $CORE_PROJ || \
  perl -0pi -e 's#</Project>#  <ItemGroup>\n    <InternalsVisibleTo Include="SystemMonitor.Tests" />\n  </ItemGroup>\n</Project>#' $CORE_PROJ

# ---------- Тести ----------
cat > $TESTS/CpuTickCalculatorTests.cs <<'EOF'
using SystemMonitor.Core.Services.Platforms;
using Xunit;

namespace SystemMonitor.Tests;

public class CpuTickCalculatorTests
{
    [Fact]
    public void FirstCall_OnlyStoresBaseline_AndReturnsZero()
    {
        var calc = new CpuTickCalculator();
        Assert.Equal(0.0, calc.Calculate(100, 200));
    }

    [Fact]
    public void HalfOfTicksIdle_Returns50Percent()
    {
        var calc = new CpuTickCalculator();
        calc.Calculate(100, 200);

        // Δidle = 50, Δtotal = 100 → 50 %
        Assert.Equal(50.0, calc.Calculate(150, 300), 3);
    }

    [Fact]
    public void AllTicksIdle_ReturnsZeroPercent()
    {
        var calc = new CpuTickCalculator();
        calc.Calculate(0, 0);
        Assert.Equal(0.0, calc.Calculate(100, 100), 3);
    }

    [Fact]
    public void NoIdleTicks_Returns100Percent()
    {
        var calc = new CpuTickCalculator();
        calc.Calculate(0, 0);
        Assert.Equal(100.0, calc.Calculate(0, 100), 3);
    }

    [Fact]
    public void ZeroDelta_ReturnsPreviousValue()
    {
        var calc = new CpuTickCalculator();
        calc.Calculate(0, 0);
        double first = calc.Calculate(50, 100);

        Assert.Equal(first, calc.Calculate(50, 100));
    }

    [Fact]
    public void CounterReset_ReturnsPreviousValue_ThenRecovers()
    {
        var calc = new CpuTickCalculator();
        calc.Calculate(0, 0);
        double before = calc.Calculate(50, 100); // 50 %

        // лічильник «обнулився»
        Assert.Equal(before, calc.Calculate(10, 20));

        // після скидання рахуємо від нової бази: Δidle = 10, Δtotal = 20 → 50 %
        Assert.Equal(50.0, calc.Calculate(20, 40), 3);
    }
}
EOF

cat > $TESTS/RateCounterTests.cs <<'EOF'
using SystemMonitor.Core.Services.Platforms;
using Xunit;

namespace SystemMonitor.Tests;

public class RateCounterTests
{
    [Fact]
    public void FirstCall_ReturnsZero()
    {
        var counter = new RateCounter();
        Assert.Equal(0.0, counter.Update(1_000));
    }

    [Fact]
    public void GrowingCounter_GivesPositiveRate()
    {
        var counter = new RateCounter();
        counter.Update(0);
        Thread.Sleep(100);

        Assert.True(counter.Update(1_000_000) > 0);
    }

    [Fact]
    public void CounterReset_NeverGivesNegativeRate()
    {
        var counter = new RateCounter();
        counter.Update(1_000_000);
        Thread.Sleep(50);

        Assert.Equal(0.0, counter.Update(10));
    }
}
EOF

cat > $TESTS/ModelTests.cs <<'EOF'
using SystemMonitor.Core.Models;
using Xunit;

namespace SystemMonitor.Tests;

public class ModelTests
{
    [Fact]
    public void MemoryMetrics_ComputesFreeAndPercent()
    {
        var memory = new MemoryMetrics(TotalBytes: 1000, UsedBytes: 250);

        Assert.Equal(750, memory.FreeBytes);
        Assert.Equal(25.0, memory.UsagePercent, 3);
    }

    [Fact]
    public void MemoryMetrics_ZeroTotal_DoesNotDivideByZero()
    {
        Assert.Equal(0.0, new MemoryMetrics(0, 0).UsagePercent);
    }

    [Fact]
    public void DiskMetrics_ComputesUsedAndPercent()
    {
        var disk = new DiskMetrics(TotalBytes: 500, FreeBytes: 125, ReadBytesPerSecond: 0, WriteBytesPerSecond: 0);

        Assert.Equal(375, disk.UsedBytes);
        Assert.Equal(75.0, disk.UsagePercent, 3);
    }

    [Fact]
    public void DiskMetrics_ZeroTotal_ReturnsZeroPercent()
    {
        Assert.Equal(0.0, new DiskMetrics(0, 0, 0, 0).UsagePercent);
    }
}
EOF

cat > $TESTS/SettingsServiceTests.cs <<'EOF'
using SystemMonitor.Core.Models;
using SystemMonitor.Core.Services;
using Xunit;

namespace SystemMonitor.Tests;

public class SettingsServiceTests : IDisposable
{
    private readonly string _dir = Path.Combine(Path.GetTempPath(), "SystemMonitorTests_" + Guid.NewGuid().ToString("N"));

    private string FilePath => Path.Combine(_dir, "settings.json");

    [Fact]
    public void Load_MissingFile_ReturnsDefaults()
    {
        var settings = new JsonSettingsService(FilePath).Load();

        Assert.Equal(1, settings.UpdateIntervalSeconds);
        Assert.Equal(100, settings.MaxProcessRows);
    }

    [Fact]
    public void SaveThenLoad_RoundTripsValues()
    {
        var service = new JsonSettingsService(FilePath);
        service.Save(new AppSettings { UpdateIntervalSeconds = 5, MaxProcessRows = 200 });

        var loaded = new JsonSettingsService(FilePath).Load();

        Assert.Equal(5, loaded.UpdateIntervalSeconds);
        Assert.Equal(200, loaded.MaxProcessRows);
    }

    [Fact]
    public void Load_CorruptFile_ReturnsDefaults()
    {
        Directory.CreateDirectory(_dir);
        File.WriteAllText(FilePath, "{ це не JSON");

        var settings = new JsonSettingsService(FilePath).Load();

        Assert.Equal(1, settings.UpdateIntervalSeconds);
    }

    public void Dispose()
    {
        if (Directory.Exists(_dir)) Directory.Delete(_dir, recursive: true);
    }
}
EOF

# Інтеграційні «димові» тести: працюють з реальною ОС, на якій запущено тести
cat > $TESTS/SystemMonitorSmokeTests.cs <<'EOF'
using System.Diagnostics;
using SystemMonitor.Core.Services;
using Xunit;

namespace SystemMonitor.Tests;

/// <summary>Перевіряють, що реалізація для поточної ОС повертає правдоподібні дані.</summary>
public class SystemMonitorSmokeTests
{
    [Fact]
    public void Factory_CreatesServiceForCurrentOs()
    {
        Assert.NotNull(SystemMonitorServiceFactory.Create());
    }

    [Fact]
    public void Cpu_IsWithinZeroAndHundred()
    {
        var service = SystemMonitorServiceFactory.Create();
        service.GetCpuMetrics();
        Thread.Sleep(300);

        var cpu = service.GetCpuMetrics();

        Assert.InRange(cpu.UsagePercent, 0.0, 100.0);
        Assert.True(cpu.LogicalCoreCount > 0);
    }

    [Fact]
    public void Memory_UsedDoesNotExceedTotal()
    {
        var memory = SystemMonitorServiceFactory.Create().GetMemoryMetrics();

        Assert.True(memory.TotalBytes > 0);
        Assert.InRange(memory.UsedBytes, 0L, memory.TotalBytes);
    }

    [Fact]
    public void Disk_HasSpaceInfoAndNonNegativeSpeeds()
    {
        var service = SystemMonitorServiceFactory.Create();
        service.GetDiskMetrics();
        Thread.Sleep(300);

        var disk = service.GetDiskMetrics();

        Assert.True(disk.TotalBytes > 0);
        Assert.InRange(disk.FreeBytes, 0L, disk.TotalBytes);
        Assert.True(disk.ReadBytesPerSecond >= 0);
        Assert.True(disk.WriteBytesPerSecond >= 0);
    }

    [Fact]
    public void Network_SpeedsAreNonNegative()
    {
        var service = SystemMonitorServiceFactory.Create();
        service.GetNetworkMetrics();
        Thread.Sleep(300);

        var net = service.GetNetworkMetrics();

        Assert.True(net.SentBytesPerSecond >= 0);
        Assert.True(net.ReceivedBytesPerSecond >= 0);
    }

    [Fact]
    public void Processes_ContainCurrentProcess()
    {
        var processes = new ProcessMonitorService().GetProcesses();

        Assert.NotEmpty(processes);
        Assert.Contains(processes, p => p.Pid == Environment.ProcessId);
    }
}
EOF

echo "Запуск тестів..."
dotnet test
