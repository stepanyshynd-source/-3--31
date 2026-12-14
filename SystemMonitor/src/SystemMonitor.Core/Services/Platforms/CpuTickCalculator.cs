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
