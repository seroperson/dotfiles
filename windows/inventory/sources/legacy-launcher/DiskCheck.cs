using System;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;

internal static class DiskCheck
{
    private const long GiB = 1L << 30;
    private const string Vhd = @"D:\WSL\archlinux\ext4.vhdx";
    private static readonly string Home = AppDomain.CurrentDomain.BaseDirectory;

    // The launcher is a GUI executable. For the full check create a console hidden
    // at creation, so PowerShell and its native descendants share an invisible console.
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct Startup {
        public int cb; public IntPtr reserved, desktop, title;
        public int x, y, width, height, charsX, charsY, fill, flags;
        public short show, reservedCount; public IntPtr reservedData, input, output, error;
    }
    [StructLayout(LayoutKind.Sequential)]
    private struct Child { public IntPtr process, thread; public int pid, tid; }
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool CreateProcess(string application, StringBuilder command,
        IntPtr processAttributes, IntPtr threadAttributes, bool inherit, uint flags,
        IntPtr environment, string directory, ref Startup startup, out Child child);
    [DllImport("kernel32.dll")] private static extern uint WaitForSingleObject(IntPtr handle, uint timeout);
    [DllImport("kernel32.dll")] private static extern bool GetExitCodeProcess(IntPtr handle, out int code);
    [DllImport("kernel32.dll")] private static extern bool CloseHandle(IntPtr handle);

    private static int FullCheck()
    {
        string exe = Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe");
        var args = new StringBuilder("\"" + exe + "\" -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File \"" +
            Path.Combine(Home, "check-wsl-disk.ps1") + "\" -Notify -FromLauncher");
        var startup = new Startup { cb = Marshal.SizeOf(typeof(Startup)), flags = 1, show = 0 };
        Child child;
        if (!CreateProcess(exe, args, IntPtr.Zero, IntPtr.Zero, false, 0x10, IntPtr.Zero, Home, ref startup, out child))
            return 2;
        try {
            int code;
            return WaitForSingleObject(child.process, uint.MaxValue) == 0 && GetExitCodeProcess(child.process, out code) ? code : 2;
        } finally { CloseHandle(child.thread); CloseHandle(child.process); }
    }

    private static bool ReadMetadata(out long bytes, out bool busy)
    {
        bytes = -1; busy = false;
        var info = new ProcessStartInfo(Path.Combine(Environment.SystemDirectory, "fsutil.exe"),
            "file queryOptimizeMetadata \"" + Vhd + "\"") {
            UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = true
        };
        using (var p = Process.Start(info)) {
            var output = p.StandardOutput.ReadToEndAsync();
            if (!p.WaitForExit(5000)) { p.Kill(); return false; }
            if (p.ExitCode != 0) return false;
            var pairs = Regex.Matches(output.Result, @"(?m):[ \t]*(\d+)[ \t]+\(0x([0-9a-fA-F]+)\)[ \t]*\r?$");
            var counts = Regex.Matches(output.Result, @"(?m):[ \t]*(\d+)[ \t]*\r?$");
            if (pairs.Count != 3 || counts.Count != 6) return false;
            long[] values = new long[3];
            for (int i=0; i<3; ++i) {
                values[i] = long.Parse(pairs[i].Groups[1].Value, CultureInfo.InvariantCulture);
                if (values[i] != Convert.ToInt64(pairs[i].Groups[2].Value, 16)) return false;
            }
            bytes = values[0];
            busy = counts[4].Groups[1].Value != "0" || counts[5].Groups[1].Value != "0";
            return bytes <= 262144 && values[1] <= values[2];
        }
    }

    internal static bool Stable(long bytes, long d, long c, bool busy,
                                long prior, long priorD, long priorC, bool priorBusy, double age)
    {
        return age >= 0 && age < 5 && d > GiB && bytes < 200000 &&
            bytes - prior < 2048 && (bytes >= 180000) == (prior >= 180000) &&
            (d < 30*GiB) == (priorD < 30*GiB) && (c < 30*GiB) == (priorC < 30*GiB) &&
            priorD-d < GiB && priorC-c < GiB && busy == priorBusy;
    }

    public static int Main()
    {
        string state = Path.Combine(Home, "last-full-check.txt");
        long bytes = -1, d = -1, c = -1;
        bool busy = false, measured = false;
        try {
            d = new DriveInfo("D").AvailableFreeSpace;
            c = new DriveInfo(Path.GetPathRoot(Environment.SystemDirectory)).AvailableFreeSpace;
            // Route space emergencies to the established stop policy before probing NTFS.
            measured = d > GiB && ReadMetadata(out bytes, out busy);
            if (measured && !File.Exists(Path.Combine(Home, "offline-next-boot.txt")) && File.Exists(state)) {
                string[] fields = File.ReadAllLines(state);
                if (fields.Length == 4 && Stable(bytes,d,c,busy,long.Parse(fields[0]),long.Parse(fields[1]),
                    long.Parse(fields[2]),bool.Parse(fields[3]),(DateTime.UtcNow-File.GetLastWriteTimeUtc(state)).TotalMinutes))
                    return 0;
            }
        } catch (Exception) { measured = false; } // Unknown or stale state always takes the full path.
        int result = FullCheck();
        if (result == 0 && measured) {
            try { File.WriteAllLines(state, new[] {bytes.ToString(),d.ToString(),c.ToString(),busy.ToString()}); }
            catch (IOException) { } catch (UnauthorizedAccessException) { } // Safe fallback is another full check.
        }
        return result;
    }
}
