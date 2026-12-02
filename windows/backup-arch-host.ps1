#Requires -Version 5.1
[CmdletBinding()]
param([Parameter(Mandatory)][ValidatePattern('^[A-Z]:$')][string]$Target, [switch]$Create)

$ErrorActionPreference = 'Stop'
$Target = $Target.ToUpperInvariant()
if ($Target -in 'C:', 'D:') { throw 'Use a separate external NTFS disk, not C: or D:' }
$partition = Get-Partition -DriveLetter $Target[0]
$sources = @(Get-Partition -DriveLetter C,D)
if ((Get-Disk -Number $partition.DiskNumber).BusType -notin 'USB', 'SATA', 'SAS', 'NVMe', 'SD', 'ATA') {
  throw 'Use an independently attached physical disk, not a VHD, virtual pool or network mapping'
}
$bootPartitions = @(Get-Partition -DiskNumber $partition.DiskNumber | Where-Object { $_.IsSystem -or $_.IsBoot })
if ($partition.DiskNumber -in $sources.DiskNumber -or $bootPartitions.Count) {
  throw 'The backup must not share a physical disk with the source'
}
$volume = Get-Volume -DriveLetter $Target[0]
if ($volume.FileSystem -ne 'NTFS') { throw 'Use a mounted NTFS backup volume' }
$protection = Get-BitLockerVolume -MountPoint $Target
if ($protection.ProtectionStatus -ne 'On' -or $protection.VolumeStatus -ne 'FullyEncrypted') {
  throw 'Use a fully BitLocker-protected destination and escrow its recovery key separately'
}
$needed = (Get-Volume -DriveLetter C,D | ForEach-Object { $_.Size - $_.SizeRemaining } | Measure-Object -Sum).Sum
if ($volume.SizeRemaining -le $needed) { throw 'Insufficient room for a full C: and D: image on this volume' }
$image = Join-Path "${Target}\" 'WindowsImageBackup'
$kit = Join-Path "${Target}\" 'arch-recovery'
if ((Test-Path -LiteralPath $image) -or (Test-Path -LiteralPath $kit)) { throw 'Use a fresh destination; keep previous backups intact' }

$store = 'D:\WSL\Arch-online-storage'
$meta = Join-Path $env:LOCALAPPDATA 'WSL-Recovery\Arch-online-storage'
$bootstrap = 'D:\WSL\archlinux\ext4.vhdx'
$spec = Get-Content -LiteralPath "$meta\store.json" -Raw | ConvertFrom-Json
$seal = Get-Content -LiteralPath "$store\ready.json" -Raw | ConvertFrom-Json
if ($spec.directory -ne $store -or !$spec.identity -or $spec.identity -cne $seal.identity -or
    !$spec.filesystem_uuid -or $spec.filesystem_uuid -ne $seal.filesystem_uuid -or
    $spec.identity -cne (Get-Content -LiteralPath "$store\migration-id" -Raw).Trim() -or
    (Get-Item -LiteralPath "$meta\control.key").Length -ne 32) { throw 'Inconsistent enrolled storage set' }
foreach ($path in $bootstrap, "$meta\slots.bin", "$meta\runtime\arch_storage_supervisor.py", "$store\original-offline.vhdx") {
  if (!(Test-Path -LiteralPath $path -PathType Leaf)) { throw "Missing $path" }
}
$task = Get-ScheduledTask -TaskName 'Arch online storage' -TaskPath '\'
Write-Host ('Image: C:, D: and critical volumes -> {0}; approx {1:N0} GiB used on C: and D:; task {2}' -f $Target, ($needed / 1GB), $task.State)
if (!$Create) { Write-Host 'Preflight only. No backup or shutdown performed.'; return }

$admin = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (!$admin.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw 'Open elevated Windows PowerShell as the distro owner' }
if ($task.State -ne 'Disabled') { throw 'Shut down WSL cleanly, then disable and stop the storage task first' }
$env:WSL_UTF8 = '1'
$running = (wsl.exe --list --running --quiet | Out-String) -replace "`0", ''
if ($LASTEXITCODE -ne 0 -or $running.Trim()) { throw 'Could not confirm that every WSL distro is stopped' }
$handles = @()
try {
  foreach ($path in $bootstrap, "$meta\supervisor.lock", "$store\.writer.lock") {
    $handles += [IO.File]::Open($path, 'Open', 'Read', 'Read')
  }
  New-Item -ItemType Directory -Path $kit | Out-Null
  Copy-Item -LiteralPath "$PSScriptRoot\restore-arch-enrollment.ps1", "$PSScriptRoot\..\doc\wsl-recovery.md" -Destination $kit
  $witness = [ordered]@{
    bootstrap = (Get-FileHash -LiteralPath $bootstrap).Hash
    slots = (Get-FileHash -LiteralPath "$meta\slots.bin").Hash
    enrollment = (Get-FileHash -LiteralPath "$meta\store.json").Hash
    supervisor = (Get-FileHash -LiteralPath "$meta\runtime\arch_storage_supervisor.py").Hash
    runtime = (Get-FileHash -LiteralPath "$meta\runtime-manifest.json").Hash
  }
  $witness | ConvertTo-Json | Set-Content -Encoding ASCII "$kit\source-hashes.json"
  Export-ScheduledTask -TaskName $task.TaskName -TaskPath $task.TaskPath | Set-Content -Encoding Unicode "$kit\source-task.xml"
  wsl.exe --version | Out-File "$kit\wsl-version.txt"
  if ($LASTEXITCODE -ne 0) { throw 'Could not record the WSL version' }
  $env:COMPUTERNAME | Set-Content "$kit\machine.txt"
  wbadmin.exe start backup "-backupTarget:$Target" '-include:C:,D:' -allCritical -vssCopy -quiet
  if ($LASTEXITCODE -ne 0) { throw "Image backup failed ($LASTEXITCODE); do not use this image for recovery" }
  wbadmin.exe get versions "-backupTarget:$Target"
  if ($LASTEXITCODE -ne 0) { throw 'Cannot read the backup catalog' }
  Write-Host 'Image created. Verify its items and perform the isolated restore drill before relying on it.'
} finally {
  foreach ($handle in $handles) { $handle.Dispose() }
  Write-Host 'When ready, re-enable and start Arch online storage before starting Arch again.'
}
