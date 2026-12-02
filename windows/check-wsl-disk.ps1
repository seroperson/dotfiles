# Runs at logon and every ten minutes. Physical moves require an offline write-excluding handle.
param([string]$Path = 'D:\WSL\archlinux\ext4.vhdx',
      [int]$WarnBytes = 180000, [int]$CriticalBytes = 200000, [int]$MinFreeGB = 30,
      [switch]$Notify, [switch]$DryRun, [switch]$Install, [string]$Log = 'D:\WSL\check-wsl-disk.log')
$layout = & (Join-Path $PSScriptRoot 'wsl-disk-layout.ps1') -Path $Path
if ($layout -ceq 'enrolled' -and -not $Install) {
  $task = Get-ScheduledTask -TaskPath '\' -TaskName 'Arch online storage' -ErrorAction Stop
  [pscustomobject]@{ ArchStorage = 'Segmented ext4'; StorageTask = $task.State; DFreeGiB = [math]::Round((Get-PSDrive D -ErrorAction Stop).Free / 1GB, 2) }
  return
}
if ($layout -cne 'conventional') { throw 'Legacy VHDX maintenance refused: root storage is enrolled or unverified' }
$TaskName = 'WSL disk health check'
# bump on any change to Register-HealthTask
$TaskVersion = 5

function Toast([string]$title, [string]$body) {
  if (-not $Notify -or $DryRun) { return }
  if ($Log) {
    $key = if ($body -match '^Only .* free on ([A-Z]):') { "space-$($Matches[1])" }
      elseif ($body -like 'Compacted*') { 'compacted' }
      elseif ($body -like 'Could not*') { 'measurement' }
      elseif ($body -like 'Windows could not*') { 'optimizer-error' }
      else { 'metadata' }
    $marker = "$Log.toast-$key"
    if ((Test-Path -LiteralPath $marker) -and (Get-Item -LiteralPath $marker).LastWriteTime -gt (Get-Date).AddHours(-6)) { return }
    [IO.File]::WriteAllText($marker, '')
  }
  try {
    $null = [Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime]
    $x = [Windows.UI.Notifications.ToastNotificationManager]::GetTemplateContent([Windows.UI.Notifications.ToastTemplateType]::ToastText02)
    $t = $x.GetElementsByTagName('text'); $t.Item(0).InnerText = $title; $t.Item(1).InnerText = $body
    $appId = '{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\WindowsPowerShell\v1.0\powershell.exe'
    [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier($appId).Show([Windows.UI.Notifications.ToastNotification]::new($x))
  } catch { Write-Log "  toast failed: $($_.Exception.Message)" }
}
function Write-Log([string]$s) { $s; if ($Log) { Add-Content -Path $Log -Value $s -Encoding UTF8 } }
function Stamp { '{0:yyyy-MM-dd HH:mm:ss}' -f (Get-Date) }
function Get-Attr {
  $out = (fsutil file queryOptimizeMetadata $Path 2>&1) -join "`n"
  # First "<number> (0x...)" line is the attribute list size (any UI language).
  $pairs = [regex]::Matches($out, '(?m):\s*(\d+)\s*\(0x([0-9a-fA-F]+)\)\s*$')
  if ($LASTEXITCODE -ne 0 -or $pairs.Count -ne 3) { return -1 }
  # The final two counters are active and pending NTFS optimizations on this volume.
  $counters = [regex]::Matches($out, '(?m):[ \t]*([0-9]+)[ \t]*\r?$')
  if ($counters.Count -ne 6) { return -1 }
  $script:optimizerBusy = $counters[4].Groups[1].Value -ne '0' -or $counters[5].Groups[1].Value -ne '0'
  $values = foreach ($pair in $pairs) {
    $value = [uint64]$pair.Groups[1].Value
    if ($value -ne [Convert]::ToUInt64($pair.Groups[2].Value,16)) { return -1 }
    $value
  }
  if ($values[0] -gt 262144 -or $values[1] -gt $values[2]) { return -1 }
  [int64]$values[0]
}
function Optimize([string]$how) {
  if ($script:optimizerBusy) {
    $script:packStatus = 809
    Write-Log '  Deferred: Windows already reports an active or pending NTFS optimization. Will recheck next run.'
    return
  }
  if ($DryRun) { Write-Log "  [dry-run] would run: fsutil file optimizeMetadata $Path ($how)"; return }
  $o = (fsutil file optimizeMetadata $Path 2>&1) -join ' '
  $script:packStatus = $LASTEXITCODE
  Write-Log ("  optimizeMetadata ({0}): exit {1}: {2}" -f $how, $LASTEXITCODE, ($o -replace '\s+', ' ').Substring(0, [math]::Min(300, ($o -replace '\s+', ' ').Length)))
}
function WslRunning {
  $out = wsl.exe -l --running -q 2>$null
  if (-not $? -or $LASTEXITCODE -ne 0) { return $null }
  (($out | Out-String) -replace "`0", '') -match '\S'
}
function Invoke-OfflinePass([string]$file, [char]$letter) {
  if (-not ('WslOfflineLayout' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

public static class WslOfflineLayout
{
    const uint FSCTL_GET_VOLUME_BITMAP = 0x0009006F;
    const uint FSCTL_GET_RETRIEVAL_POINTERS = 0x00090073;
    const uint FSCTL_MOVE_FILE = 0x00090074;
    const int ERROR_MORE_DATA = 234;
    const int ERROR_HANDLE_EOF = 38;
    const long Unit = 16;

    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    static extern SafeFileHandle CreateFileW(string name, uint access, uint share, IntPtr sa, uint disposition, uint flags, IntPtr template);
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool DeviceIoControl(SafeFileHandle h, uint code, byte[] inBuf, int inSize, byte[] outBuf, int outSize, out int returned, IntPtr overlapped);
    public static SafeFileHandle OpenVolume(char letter)
    {
        var h = CreateFileW(@"\\.\" + letter + ":", 0x80000000, 3, IntPtr.Zero, 3, 0, IntPtr.Zero);
        if (h.IsInvalid) throw new Win32Exception(Marshal.GetLastWin32Error());
        return h;
    }

    // Deny write and delete sharing for the entire pass, including the snapshot.
    public static SafeFileHandle OpenFile(string path)
    {
        var h = CreateFileW(path, 0x80000000, 1, IntPtr.Zero, 3, 0, IntPtr.Zero);
        if (h.IsInvalid) throw new Win32Exception(Marshal.GetLastWin32Error());
        return h;
    }

    // Each entry: vcn, clusters, lcn (-1 for a hole)
    public static List<long[]> Extents(SafeFileHandle file)
    {
        var list = new List<long[]>();
        var outBuf = new byte[4 << 20];
        long start = 0;
        while (true)
        {
            int ret;
            bool ok = DeviceIoControl(file, FSCTL_GET_RETRIEVAL_POINTERS, BitConverter.GetBytes(start), 8, outBuf, outBuf.Length, out ret, IntPtr.Zero);
            int err = ok ? 0 : Marshal.GetLastWin32Error();
            if (!ok && err == ERROR_HANDLE_EOF) break;
            if (!ok && err != ERROR_MORE_DATA) throw new Win32Exception(err);
            int count = BitConverter.ToInt32(outBuf, 0);
            long vcn = BitConverter.ToInt64(outBuf, 8);
            for (int i = 0; i < count; i++)
            {
                long next = BitConverter.ToInt64(outBuf, 16 + i * 16);
                list.Add(new long[] { vcn, next - vcn, BitConverter.ToInt64(outBuf, 24 + i * 16) });
                vcn = next;
            }
            if (ok || count == 0) break;
            start = vcn;
        }
        return list;
    }

    // Free cluster runs, each: lcn, clusters, from one bitmap snapshot
    public static List<long[]> FreeRuns(SafeFileHandle volume)
    {
        var runs = new List<long[]>();
        var outBuf = new byte[64 << 20];
        long start = 0, runStart = -1, end = 0;
        while (true)
        {
            int ret;
            bool ok = DeviceIoControl(volume, FSCTL_GET_VOLUME_BITMAP, BitConverter.GetBytes(start), 8, outBuf, outBuf.Length, out ret, IntPtr.Zero);
            int err = ok ? 0 : Marshal.GetLastWin32Error();
            if (!ok && err != ERROR_MORE_DATA) throw new Win32Exception(err);
            long first = BitConverter.ToInt64(outBuf, 0);
            long bits = Math.Min(BitConverter.ToInt64(outBuf, 8), (long)(ret - 16) * 8);
            for (long i = 0; i < bits; i++)
            {
                bool used = (outBuf[16 + (i >> 3)] & (1 << (int)(i & 7))) != 0;
                long lcn = first + i;
                if (!used) { if (runStart < 0) runStart = lcn; }
                else if (runStart >= 0) { runs.Add(new long[] { runStart, lcn - runStart }); runStart = -1; }
            }
            end = first + bits;
            if (ok) break;
            start = end;
        }
        if (runStart >= 0) runs.Add(new long[] { runStart, end - runStart });
        return runs;
    }

    static int Move(SafeFileHandle volume, SafeFileHandle file, long vcn, long lcn, long clusters)
    {
        var buf = new byte[32];
        BitConverter.GetBytes(file.DangerousGetHandle().ToInt64()).CopyTo(buf, 0);
        BitConverter.GetBytes(vcn).CopyTo(buf, 8);
        BitConverter.GetBytes(lcn).CopyTo(buf, 16);
        BitConverter.GetBytes((int)clusters).CopyTo(buf, 24);
        int ret;
        return DeviceIoControl(volume, FSCTL_MOVE_FILE, buf, buf.Length, null, 0, out ret, IntPtr.Zero) ? 0 : Marshal.GetLastWin32Error();
    }

    public static int Consolidate(string path, char drive)
    {
        using (var file = OpenFile(path))
        using (var volume = OpenVolume(drive))
        {
            var runs = Extents(file);
            var gaps = FreeRuns(volume);
            gaps.Sort((a,b) => b[1].CompareTo(a[1]));
            // Four complete fragments inside one aligned, fully allocated MiB guarantee
            // that joining the window removes extents even when its ends split a run.
            const long window = 256;
            var pieces = new Dictionary<long,int>();
            var holes = new HashSet<long>();
            foreach (var run in runs)
            {
                long first = run[0] / window, last = (run[0] + run[1] - 1) / window;
                if (run[2] < 0)
                    for (long i = first; i <= last; i++) holes.Add(i);
                else if (first == last)
                {
                    int count;
                    pieces.TryGetValue(first, out count);
                    pieces[first] = count + 1;
                }
            }
            long end = runs.Count == 0 ? 0 : runs[runs.Count-1][0] + runs[runs.Count-1][1];
            int moves = 0, gap = 0;
            foreach (var entry in pieces)
            {
                long vcn = entry.Key * window;
                if (entry.Value < 4 || holes.Contains(entry.Key) || vcn + window > end) continue;
                while (gap < gaps.Count)
                {
                    var free = gaps[gap];
                    long dest = (free[0]+Unit-1)/Unit*Unit, next = dest+window;
                    if (next > free[0]+free[1]) { gap++; continue; }
                    int error = Move(volume, file, vcn, dest, window);
                    if (error != 0) throw new Win32Exception(error);
                    free[1] -= next-free[0];
                    free[0] = next;
                    moves++;
                    break;
                }
                if (moves >= 32 || gap == gaps.Count) break;
            }
            return moves;
        }
    }
}
'@
  }
  [WslOfflineLayout]::Consolidate($file, $letter)
}
function Register-HealthTask {
  $user = "$env:USERDOMAIN\$env:USERNAME"
  $action = New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -WorkingDirectory $PSScriptRoot `
    -Argument "-WindowStyle Hidden -NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$PSCommandPath`" -Notify"
  $triggers = @(
    (New-ScheduledTaskTrigger -AtLogOn -User $user),
    (New-ScheduledTaskTrigger -Once -At (Get-Date).Date -RepetitionInterval (New-TimeSpan -Minutes 10))
  )
  $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable `
    -MultipleInstances IgnoreNew -ExecutionTimeLimit ([TimeSpan]::Zero)
  $principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Highest
  $description = "Ten-minute/logon check of the verified conventional Arch VHDX. Compacts online or while WSL is already stopped and alerts when critical. Log: $Log [v$TaskVersion]"
  Register-ScheduledTask -TaskName $TaskName -Description $description -Action $action -Trigger $triggers `
    -Settings $settings -Principal $principal -Force | Out-Null
  Write-Log "$(Stamp)  registered '$TaskName' [v$TaskVersion] to run $PSCommandPath"
}

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if ($Install) {
  if (-not $isAdmin) {
    Start-Process powershell.exe -Verb RunAs -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" -Install"
    exit 0
  }
  Register-HealthTask
  exit 0
}
$drive = $Path.Substring(0, 1)
$free = [math]::Round((Get-PSDrive $drive).Free / 1GB, 1)
if ($free -lt $MinFreeGB) { Write-Log "  WARN: only $free GB free on ${drive}:"; Toast 'WSL disk check' "Only $free GB free on ${drive}:. Check host space before starting a large build." }
$systemDrive = $env:SystemDrive.TrimEnd(':')
if ($systemDrive -ne $drive) {
  $systemFreeBytes = (Get-PSDrive $systemDrive).Free
  $systemFree = [math]::Round($systemFreeBytes / 1GB, 1)
  Write-Log "$(Stamp)  $systemFree GB free on ${systemDrive}:"
  if ($systemFreeBytes -lt $MinFreeGB * 1GB) { Write-Log "  WARN: only $systemFree GB free on ${systemDrive}:"; Toast 'WSL disk check' "Only $systemFree GB free on ${systemDrive}:. Free Windows disk space so the page file can grow; host memory exhaustion can crash WSL." }
}
$attr = Get-Attr
if ($attr -lt 0) { Write-Log "$(Stamp)  could not read NTFS metadata of $Path"; Toast 'WSL disk check' "Could not read the WSL disk's NTFS metadata. Is $Path still there?"; exit 2 }
Write-Log ("{0}  attribute list {1:N0} / 262,144 bytes ({2:N0}%), {3} GB free on {4}:{5}" -f (Stamp), $attr, (100 * $attr / 262144), $free, $drive, $(if ($DryRun) { '  [dry-run]' } else { '' }))

$resultCode = 0
if ($attr -ge $WarnBytes) {
  if (-not $isAdmin -and -not $DryRun) { Write-Log '  WARN: above threshold but not elevated; cannot fix'; Toast 'WSL disk check' 'NTFS metadata is high. Run the health checker elevated to compact.'; exit 1 }
  $running = WslRunning
  if ($null -eq $running) { Optimize 'online, WSL status unavailable' }
  elseif ($running) { Optimize 'online, WSL running' }
  else { Optimize 'offline, WSL already stopped' }
  $final = if ($DryRun) { $attr } else { Get-Attr }
  if ($final -lt 0) {
    Write-Log '  WARN: could not verify NTFS metadata after compaction'
    Toast 'WSL disk check' 'Could not verify NTFS metadata after compaction. Check the disk health log.'
    $resultCode = 2
  } else {
    Write-Log ("  result: {0:N0} bytes ({1:N0}%)" -f $final, (100 * $final / 262144))
  }
  if (-not $DryRun -and $script:packStatus -ne 0) {
    if ($script:packStatus -eq 809) {
      Toast 'WSL disk check' 'Windows is busy optimizing NTFS. Disk maintenance is deferred until the volume is ready.'
    } else {
      Write-Log '  ERROR: optimizer failed; see its exit code above'
      Toast 'WSL disk check' 'Windows could not pack the WSL disk metadata. Check the optimizer exit code in the health log.'
    }
    $resultCode = 2
  }
  if ($resultCode -eq 0 -and -not $DryRun -and $running -eq $false -and
      $final -ge $WarnBytes -and $final -lt 212000 -and $free -ge 10) {
    try {
      $volume = Get-Volume -DriveLetter $drive -ErrorAction Stop
      if ($volume.FileSystem -ne 'NTFS' -or $volume.AllocationUnitSize -ne 4096) { throw 'Expected NTFS with 4 KiB clusters' }
      $moves = Invoke-OfflinePass $Path $drive
      Write-Log "  offline consolidation: $moves windows moved"
      if ($moves -eq 0) {
        Write-Log '  No suitable free range or fragmented window. Metadata remains elevated.'
      } else {
        Optimize 'after offline moves'
        $final = Get-Attr
        if ($script:packStatus -ne 0 -or $final -lt 0) { throw 'Could not verify final packing' }
        Write-Log "  after offline consolidation: $final bytes"
      }
    } catch {
      Write-Log "  offline consolidation deferred: $($_.Exception.Message)"
      $resultCode = 2
    }
  }
  if ($final -ge $CriticalBytes) {
    if ($resultCode -eq 0) { $resultCode = 1 }
    Write-Log ('  CRITICAL: NTFS metadata at {0:N0}% of the limit. VHDX maintenance needed.' -f (100 * $final / 262144))
    Toast 'WSL disk check' ("NTFS metadata at {0:N0}% of the limit. Free space on ${drive}: and plan VHDX defragmentation." -f (100 * $final / 262144))
  }
  elseif ($resultCode -eq 0 -and -not $DryRun -and $final -lt $attr) { Toast 'WSL disk check' ("Compacted WSL disk metadata: {0:N0}% -> {1:N0}% of the NTFS limit." -f (100 * $attr / 262144), (100 * $final / 262144)) }
}
# last, so a definition change never cuts the health check short
if ($isAdmin -and -not $DryRun) {
  $task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
  if (-not $task -or -not "$($task.Description)".EndsWith("[v$TaskVersion]")) { Register-HealthTask }
}
exit $resultCode
