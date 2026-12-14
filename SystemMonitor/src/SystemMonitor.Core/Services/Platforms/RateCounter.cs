using System.Diagnostics;

namespace SystemMonitor.Core.Services.Platforms;

/// <summary>Перетворює накопичувальний лічильник (байти від старту) на швидкість (байт/с).</summary>
internal sealed class RateCounter
{
    private ulong _previous;
    private long _previousStamp;
    private bool _hasPrevious;

    public double Update(ulong cumulative)
    {
        long now = Stopwatch.GetTimestamp();

        if (!_hasPrevious)
        {
            _previous = cumulative;
            _previousStamp = now;
            _hasPrevious = true;
            return 0;
        }

        double seconds = (now - _previousStamp) / (double)Stopwatch.Frequency;
        double rate = 0;

        // Лічильник міг обнулитися (перезавантаження драйвера) — тоді швидкість 0, а не від'ємна.
        if (seconds > 0 && cumulative >= _previous)
            rate = (cumulative - _previous) / seconds;

        _previous = cumulative;
        _previousStamp = now;
        return rate;
    }
}
