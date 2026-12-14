namespace SystemMonitor.Core.Services.Platforms;

/// <summary>Місце на основному диску: системний диск у Windows, корінь «/» в Linux та macOS.</summary>
internal static class DriveSpaceReader
{
    public static (long Total, long Free) Read()
    {
        try
        {
            string root = OperatingSystem.IsWindows()
                ? Path.GetPathRoot(Environment.SystemDirectory) ?? "C:\\"
                : "/";

            var drive = new DriveInfo(root);
            return (drive.TotalSize, drive.AvailableFreeSpace);
        }
        catch
        {
            return (0, 0);
        }
    }
}
