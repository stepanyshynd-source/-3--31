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
