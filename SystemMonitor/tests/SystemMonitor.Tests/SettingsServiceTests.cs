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
