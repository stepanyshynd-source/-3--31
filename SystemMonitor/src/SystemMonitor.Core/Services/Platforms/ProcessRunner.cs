using System.Diagnostics;

namespace SystemMonitor.Core.Services.Platforms;

internal readonly record struct RunResult(int ExitCode, string Output);

/// <summary>Запускає зовнішню утиліту з тайм-аутом і повертає її вивід (stdout).</summary>
internal static class ProcessRunner
{
    public static RunResult? Run(string file, IEnumerable<string> args, int timeoutMs = 5000)
    {
        try
        {
            var info = new ProcessStartInfo(file)
            {
                RedirectStandardOutput = true,
                RedirectStandardError = true,
                UseShellExecute = false,
                CreateNoWindow = true
            };
            foreach (var arg in args) info.ArgumentList.Add(arg);

            using var process = Process.Start(info);
            if (process is null) return null;

            // Читаємо обидва потоки асинхронно, щоб утиліта не зависла на повному буфері.
            var stdout = process.StandardOutput.ReadToEndAsync();
            var stderr = process.StandardError.ReadToEndAsync();

            if (!process.WaitForExit(timeoutMs))
            {
                try { process.Kill(true); } catch { /* вже завершився */ }
                return null;
            }

            process.WaitForExit(); // дочекатися завершення читання потоків
            return new RunResult(process.ExitCode, stdout.Result);
        }
        catch
        {
            return null; // утиліти немає або немає прав на запуск
        }
    }
}
