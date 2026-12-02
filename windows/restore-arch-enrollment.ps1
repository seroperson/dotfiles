#Requires -Version 5.1
[CmdletBinding()]
param([string]$Python = 'C:\Program Files\Python310\python.exe', [switch]$Register)

$ErrorActionPreference = 'Stop'
$env:WSL_UTF8 = '1'
$store = 'D:\WSL\Arch-online-storage'
$bootstrap = 'D:\WSL\archlinux\ext4.vhdx'
$meta = Join-Path $env:LOCALAPPDATA 'WSL-Recovery\Arch-online-storage'
$taskName = 'Arch online storage'
$account = [Security.Principal.WindowsIdentity]::GetCurrent().Name
$pythonw = Join-Path (Split-Path -Parent $Python) 'pythonw.exe'

$registry = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Lxss'
if (Test-Path -LiteralPath $registry) {
  $existing = @(Get-ChildItem -LiteralPath $registry | Get-ItemProperty | Where-Object DistributionName -eq 'archlinux')
  if ($existing.Count) { throw 'Refusing an existing archlinux registration; this is for a fresh Windows instance' }
}
$tasks = @(Get-ScheduledTask -TaskPath '\')
if ($taskName -in $tasks.TaskName) { throw 'Refusing an existing storage task' }
if ($tasks | Where-Object { $_.TaskName -eq 'WSL disk health check' -and $_.State -ne 'Disabled' }) {
  throw 'Disable legacy VHDX maintenance before restoring the segmented root'
}
if ((Get-Volume -DriveLetter D).FileSystem -ne 'NTFS') { throw 'The enrolled store requires D: on NTFS' }
foreach ($file in $Python, $pythonw, $bootstrap, "$meta\runtime\arch_storage_supervisor.py", "$meta\runtime\wsl_block_service.py",
                  "$meta\control.key", "$meta\slots.bin", "$store\original-offline.vhdx", "$store\migration-id") {
  if (!(Test-Path -LiteralPath $file -PathType Leaf)) { throw "Missing restored file: $file" }
}
$spec = Get-Content -LiteralPath "$meta\store.json" -Raw | ConvertFrom-Json
$seal = Get-Content -LiteralPath "$store\ready.json" -Raw | ConvertFrom-Json
if ($spec.directory -ne $store -or !$spec.identity -or $spec.identity -cne $seal.identity -or
    $spec.identity -cne (Get-Content -LiteralPath "$store\migration-id" -Raw).Trim() -or
    !$spec.filesystem_uuid -or $spec.filesystem_uuid -ne $seal.filesystem_uuid -or (Get-Item -LiteralPath "$meta\control.key").Length -ne 32) {
  throw 'The Windows configuration and D: member set do not match'
}
if (!$Register) { Write-Host 'Paths and enrollment match. No inventory scan, registration or startup performed.'; return }

$witness = Get-Content -LiteralPath "$PSScriptRoot\source-hashes.json" -Raw | ConvertFrom-Json
$files = @{
  bootstrap = $bootstrap
  slots = "$meta\slots.bin"
  enrollment = "$meta\store.json"
  supervisor = "$meta\runtime\arch_storage_supervisor.py"
  runtime = "$meta\runtime-manifest.json"
}
foreach ($name in $files.Keys) {
  if ((Get-FileHash -LiteralPath $files[$name]).Hash -ne $witness.$name) { throw "Wrong recovery copy: $name" }
}
$runtime = Get-Content -LiteralPath $files.runtime -Raw | ConvertFrom-Json
foreach ($entry in $runtime.PSObject.Properties) {
  if ($entry.Name -notmatch '^[a-zA-Z0-9_]+\.py$' -or
      (Get-FileHash -LiteralPath (Join-Path "$meta\runtime" $entry.Name)).Hash -ne $entry.Value) {
    throw "Runtime does not match source manifest: $($entry.Name)"
  }
}
& $Python -I "$meta\runtime\wsl_block_service.py" --check "$meta\store.json"
if ($LASTEXITCODE -ne 0) { throw "Storage inventory check failed; inspect $meta\check.log on the restored copy" }
$user = New-ScheduledTaskPrincipal -UserId $account -LogonType Interactive -RunLevel Limited
$trigger = New-ScheduledTaskTrigger -AtLogOn -User $account
$action = New-ScheduledTaskAction -Execute $pythonw -Argument "-I `"$meta\runtime\arch_storage_supervisor.py`" `"$meta\store.json`""
$settings = New-ScheduledTaskSettingsSet -Hidden -MultipleInstances IgnoreNew -StartWhenAvailable -AllowStartIfOnBatteries `
  -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 20 -RestartInterval (New-TimeSpan -Minutes 1)
wsl.exe --import-in-place archlinux $bootstrap
if ($LASTEXITCODE -ne 0) { throw 'WSL registration failed; the storage task was not installed' }
Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger -Principal $user -Settings $settings | Out-Null
Write-Host 'Registered the restored bootstrap and sign-in task. Start the task, then verify Arch using the recovery checklist.'
