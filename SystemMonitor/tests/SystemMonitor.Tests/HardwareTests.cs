using SystemMonitor.Core.Models;
using SystemMonitor.Core.Services.Platforms;
using Xunit;

namespace SystemMonitor.Tests;

public class SmartctlParsingTests
{
    private const string NvmeJson = """
    {
      "device": { "name": "/dev/nvme0", "protocol": "NVMe" },
      "model_name": "Samsung SSD 980 1TB",
      "serial_number": "S6XXXX",
      "firmware_version": "2B4QFXO7",
      "user_capacity": { "bytes": 1000204886016 },
      "smart_status": { "passed": true },
      "nvme_smart_health_information_log": {
        "critical_warning": 0, "temperature": 38, "available_spare": 100,
        "available_spare_threshold": 10, "percentage_used": 3,
        "data_units_read": 1000, "data_units_written": 2000,
        "power_cycles": 120, "power_on_hours": 3400, "unsafe_shutdowns": 7, "media_errors": 0
      }
    }
    """;

    private const string AtaJson = """
    {
      "device": { "name": "/dev/sda", "protocol": "ATA" },
      "model_name": "WDC WD10EZEX",
      "serial_number": "WD-1",
      "firmware_version": "01.01A01",
      "user_capacity": { "bytes": 1000204886016 },
      "rotation_rate": 7200,
      "smart_status": { "passed": true },
      "temperature": { "current": 35 },
      "power_on_time": { "hours": 12000 },
      "power_cycle_count": 900,
      "ata_smart_attributes": { "table": [
        { "id": 5, "name": "Reallocated_Sector_Ct", "value": 100, "worst": 100, "thresh": 36,
          "raw": { "value": 8, "string": "8" } }
      ] }
    }
    """;

    [Fact]
    public void Nvme_ParsesHealthCountersAndBytes()
    {
        var disk = SmartctlReader.Parse(NvmeJson, "/dev/nvme0", out _);

        Assert.NotNull(disk);
        Assert.Equal(DiskHealthStatus.Good, disk!.Status);
        Assert.Equal("Samsung SSD 980 1TB", disk.Model);
        Assert.Equal(38, disk.TemperatureC);
        Assert.Equal(3400, disk.PowerOnHours);
        Assert.Equal(120, disk.PowerCycles);
        Assert.Equal(7, disk.UnsafeShutdowns);
        Assert.Equal(3, disk.PercentUsed);
        Assert.Equal(2000L * 512_000, disk.TotalBytesWritten);
    }

    [Fact]
    public void Ata_ReallocatedSectors_GiveCautionStatus()
    {
        var disk = SmartctlReader.Parse(AtaJson, "/dev/sda", out _);

        Assert.NotNull(disk);
        Assert.Equal(DiskHealthStatus.Caution, disk!.Status);
        Assert.Single(disk.Attributes);
        Assert.Contains("HDD", disk.MediaType);
        Assert.Equal(12000, disk.PowerOnHours);
    }

    [Fact]
    public void FailedSmartStatus_IsBad()
    {
        var json = NvmeJson.Replace("\"passed\": true", "\"passed\": false");
        Assert.Equal(DiskHealthStatus.Bad, SmartctlReader.Parse(json, "/dev/nvme0", out _)!.Status);
    }

    [Fact]
    public void PermissionError_ReturnsNullWithMessage()
    {
        const string json = """
        { "smartctl": { "messages": [ { "string": "Permission denied", "severity": "error" } ] } }
        """;

        Assert.Null(SmartctlReader.Parse(json, "/dev/disk0", out var error));
        Assert.Equal("Permission denied", error);
    }

    [Fact]
    public void InvalidJson_ReturnsNull()
    {
        Assert.Null(SmartctlReader.Parse("не json", "/dev/x", out var error));
        Assert.NotNull(error);
    }
}

public class BatteryTests
{
    [Fact]
    public void MacBattery_ParsesIoregOutput()
    {
        const string ioreg = """
        +-o AppleSmartBattery  <class AppleSmartBattery, id 0x1, registered, matched, active>
          {
            "CycleCount" = 123
            "DesignCapacity" = 6249
            "NominalChargeCapacity" = 5900
            "MaxCapacity" = 100
            "CurrentCapacity" = 80
            "IsCharging" = No
            "ExternalConnected" = No
            "FullyCharged" = No
            "BatteryInstalled" = Yes
            "Temperature" = 3050
            "Voltage" = 12700
            "TimeRemaining" = 360
          }
        """;

        var battery = MacOsBatteryService.Build(MacOsBatteryService.Parse(ioreg));

        Assert.True(battery.IsPresent);
        Assert.Equal(80, battery.Percent);
        Assert.Equal(123, battery.CycleCount);
        Assert.Equal(BatteryState.Discharging, battery.State);
        Assert.Equal(TimeSpan.FromHours(6), battery.TimeRemaining);
        Assert.Equal(30.5, battery.TemperatureC!.Value, 3);
        Assert.Equal(12.7, battery.VoltageV!.Value, 3);
        Assert.Equal(94.4, battery.HealthPercent!.Value, 1);
    }

    [Fact]
    public void EmptyIoreg_MeansNoBattery()
    {
        Assert.False(MacOsBatteryService.Build(new Dictionary<string, string>()).IsPresent);
    }

    [Fact]
    public void HealthPercent_IsClampedToHundred()
    {
        var battery = new BatteryMetrics(true, 50, BatteryState.Full, null, null, 1000, 1200, null, null);
        Assert.Equal(100.0, battery.HealthPercent!.Value, 3);
    }
}
