# Automatic health check + fix for the WSL disk file's NTFS fragment metadata.
# NTFS caps a file's attribute list at 262,144 bytes; at the cap, writes that need new space fail
# (ERROR_FILE_SYSTEM_LIMITATION) and the Linux filesystem inside can get corrupted.
#
# Run by the scheduled task "WSL disk health check" (elevated, hourly + at logon). Logic:
#   attr >= WarnBytes      -> compact online with fsutil optimizeMetadata (WSL keeps running)
#   still >= CriticalBytes -> if WSL is running: notify, wait GraceMinutes, wsl --shutdown, compact, restart Distro
#                             if WSL is not running: compact offline right away
#   low free space on D:   -> notify; nothing inside WSL stops its writes
# -DryRun logs what it would do without compacting or stopping WSL.
# home-manager (nix/wsl.nix) copies it to D:\WSL on every switch, where the task runs it even with WSL stopped
# -Install registers the task (asks for UAC); an elevated run re-registers it when $TaskVersion changed
param([string]$Path = 'D:\WSL\archlinux\ext4.vhdx', [string]$Distro = 'archlinux',
      [int]$WarnBytes = 215000, [int]$CriticalBytes = 235000, [int]$MinFreeGB = 30, [int]$GraceMinutes = 5,
      [switch]$Notify, [switch]$DryRun, [switch]$Install, [string]$Log = 'D:\WSL\check-wsl-disk.log')
$TaskName = 'WSL disk health check'
# bump on any change to Register-HealthTask
$TaskVersion = 1

function Toast([string]$title, [string]$body) {
  if (-not $Notify) { return }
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
  $m = [regex]::Match($out, ':\s*(\d+)\s*\(0x[0-9a-fA-F]+\)')
  if ($m.Success) { [int64]$m.Groups[1].Value } else { -1 }
}
function Optimize([string]$how) {
  if ($DryRun) { Write-Log "  [dry-run] would run: fsutil file optimizeMetadata $Path ($how)"; return }
  $o = (fsutil file optimizeMetadata $Path 2>&1) -join ' '
  Write-Log ("  optimizeMetadata ({0}): exit {1}: {2}" -f $how, $LASTEXITCODE, ($o -replace '\s+', ' ').Substring(0, [math]::Min(300, ($o -replace '\s+', ' ').Length)))
}
function WslRunning { (((wsl.exe -l --running -q) 2>$null | Out-String) -replace "`0", '') -match '\S' }
function Register-HealthTask {
  $user = "$env:USERDOMAIN\$env:USERNAME"
  $action = New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\conhost.exe" -WorkingDirectory $PSScriptRoot `
    -Argument "--headless powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$PSCommandPath`" -Notify"
  $triggers = @(
    (New-ScheduledTaskTrigger -AtLogOn -User $user),
    (New-ScheduledTaskTrigger -Once -At (Get-Date).Date -RepetitionInterval (New-TimeSpan -Hours 1))
  )
  $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable `
    -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 30)
  $principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Highest
  $description = "Hourly/logon check of the WSL disk NTFS metadata; compacts online, or restarts WSL with a $GraceMinutes-minute warning when critical. Log: $Log [v$TaskVersion]"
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
if ($free -lt $MinFreeGB) { Write-Log "  WARN: only $free GB free on ${drive}:"; Toast 'WSL disk check' "Only $free GB free on ${drive}:. Free space before it fills up; 'just release-space' in WSL returns what Linux deleted." }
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

if ($attr -ge $WarnBytes) {
  if (-not $isAdmin) { Write-Log '  WARN: above threshold but not elevated; cannot fix'; Toast 'WSL disk check' 'NTFS metadata is high; run D:\WSL\fix-wsl-disk.ps1'; exit 1 }
  $running = WslRunning
  if (-not $running) { Optimize 'offline, WSL not running' }
  else {
    Optimize 'online, WSL running'
    $after = if ($DryRun) { $attr } else { Get-Attr }
    Write-Log ("  after online attempt: {0:N0} bytes" -f $after)
    if ($after -ge $CriticalBytes) {
      Write-Log "  CRITICAL: restarting WSL in $GraceMinutes min to compact offline"
      Toast 'WSL will restart' ("The WSL disk needs maintenance (NTFS metadata at {0:N0}% of the limit). WSL restarts in {1} minutes; save your work." -f (100 * $after / 262144), $GraceMinutes)
      if ($DryRun) { Write-Log "  [dry-run] would wait $GraceMinutes min, wsl --shutdown, compact, start $Distro" }
      else {
        Start-Sleep -Seconds ($GraceMinutes * 60)
        wsl.exe --shutdown
        Start-Sleep -Seconds 5
        Optimize 'offline, after wsl --shutdown'
        Start-Process wsl.exe -ArgumentList "-d $Distro --exec /bin/true" -WindowStyle Hidden
        Write-Log "  restarted $Distro"
      }
    }
  }
  $final = if ($DryRun) { $attr } else { Get-Attr }
  Write-Log ("  result: {0:N0} bytes ({1:N0}%)" -f $final, (100 * $final / 262144))
  if ($final -ge $CriticalBytes) { Toast 'WSL disk check' ("NTFS metadata still at {0:N0}% of the limit after compaction. The VHDX needs defragmenting; free space on D: helps." -f (100 * $final / 262144)) }
  elseif (-not $DryRun -and $final -lt $attr) { Toast 'WSL disk check' ("Compacted WSL disk metadata: {0:N0}% -> {1:N0}% of the NTFS limit." -f (100 * $attr / 262144), (100 * $final / 262144)) }
}
# last, so a definition change never cuts the health check short
if ($isAdmin -and -not $DryRun) {
  $task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
  if (-not $task -or -not "$($task.Description)".EndsWith("[v$TaskVersion]")) { Register-HealthTask }
}
exit 0
