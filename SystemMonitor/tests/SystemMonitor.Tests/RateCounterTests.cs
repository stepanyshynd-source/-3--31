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
