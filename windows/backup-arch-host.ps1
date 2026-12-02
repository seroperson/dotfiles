#Requires -Version 5.1
[CmdletBinding(DefaultParameterSetName='Backup')]
param([Parameter(Mandatory,ParameterSetName='Backup')][ValidatePattern('^[A-Z]:$')][string]$Target,
      [Parameter(ParameterSetName='Backup')][switch]$Create,
      [Parameter(Mandatory,ParameterSetName='Measure')][switch]$Measure)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\recovery-catalog.ps1"
$sourceVolumes = @(Get-Volume -DriveLetter C,D)
$systemPartitions = @(Get-Partition | Where-Object { ($_.IsSystem -or $_.Type -eq 'Recovery') -and $_.DriveLetter -notin 'C','D' })
$used = [int64](($sourceVolumes | ForEach-Object { $_.Size - $_.SizeRemaining } | Measure-Object -Sum).Sum)
$bootAllowance = [int64](($systemPartitions | Measure-Object Size -Sum).Sum)
$needed = [int64][math]::Ceiling(($used + $bootAllowance) * 1.05)
if ($Measure) {
  $sourceVolumes | Select-Object DriveLetter, @{n='UsedBytes';e={$_.Size - $_.SizeRemaining}}, SizeRemaining
  Write-Host ("C: and D: {0:N0} bytes; boot/recovery partition allowance {1:N0} bytes; planning budget with 5% headroom {2:N0} bytes ({3:N2} TiB)" -f $used,$bootAllowance,$needed,($needed / 1TB))
  return
}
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
if ($volume.SizeRemaining -le $needed) { throw "Insufficient room: allow $needed bytes for C:, D:, boot partitions and headroom" }
$image = Join-Path "${Target}\" 'WindowsImageBackup'
$publishedKit = Join-Path "${Target}\" 'arch-recovery'
$kit = "$publishedKit.incomplete"
$marker = Join-Path "${Target}\" 'arch-recovery-media.id'
if ((Test-Path -LiteralPath $image) -or (Test-Path -LiteralPath $kit) -or (Test-Path -LiteralPath $publishedKit) -or (Test-Path -LiteralPath $marker)) { throw 'Use a fresh destination; keep previous backups intact' }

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
Write-Host ('Image: C:, D: and critical volumes -> {0}; approx {1:N0} GiB used on C: and D:; task {2}' -f $Target, ($used / 1GB), $task.State)
if (!$Create) { Write-Host 'Preflight only. No backup or shutdown performed.'; return }

$admin = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (!$admin.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw 'Open elevated Windows PowerShell as the distro owner' }
if ($task.State -ne 'Ready' -or !$task.Settings.Enabled) { throw 'After a clean WSL shutdown, stop the storage task but leave its sign-in trigger enabled for the restored PC' }
$owner = [Security.Principal.WindowsIdentity]::GetCurrent()
$triggers = @($task.Triggers | Where-Object { $_.CimClass.CimClassName -eq 'MSFT_TaskLogonTrigger' -and $_.Enabled -and $_.UserId -in $owner.Name,$owner.User.Value })
if ($triggers.Count -ne 1 -or $task.Actions.Count -ne 1 -or $task.Actions[0].Execute -ine "$env:ProgramFiles\Python310\pythonw.exe" -or
    $task.Actions[0].Arguments -ine "-I `"$meta\runtime\arch_storage_supervisor.py`" `"$meta\store.json`"") { throw 'Storage logon action does not match the enrolled owner and runtime' }
if (Get-ScheduledTask -TaskPath '\' | Where-Object { $_.TaskName -eq 'WSL disk health check' -and $_.State -ne 'Disabled' }) { throw 'Keep the legacy disk task disabled' }
if ($env:LOCALAPPDATA -ine "$env:USERPROFILE\AppData\Local" -or (Split-Path $env:USERPROFILE -Parent) -ine 'C:\Users') { throw 'Unsupported source profile location' }
$sourceProfile = Split-Path $env:USERPROFILE -Leaf
$volumeIds = @($sourceVolumes | ForEach-Object { Get-VolumeGuid $_ })
$efi = @($systemPartitions | Where-Object IsSystem | ForEach-Object { $_.AccessPaths } | Where-Object { $_ -like '*Volume{*' })
if ($volumeIds.Count -ne 2 -or $efi.Count -ne 1) { throw 'Expected C:, D: and one active EFI volume' }
$volumeIds += Get-VolumeGuid ([pscustomobject]@{Path=$efi[0]})
$kitId = [guid]::NewGuid().ToString()
$env:WSL_UTF8 = '1'
$running = (wsl.exe --list --running --quiet | Out-String) -replace "`0", ''
if ($LASTEXITCODE -ne 0 -or $running.Trim()) { throw 'Could not confirm that every WSL distro is stopped' }
$handles = @()
try {
  foreach ($path in $bootstrap, "$meta\supervisor.lock", "$store\.writer.lock") {
    $handles += [IO.File]::Open($path, 'Open', 'Read', 'Read')
  }
  $cPlan = @(Get-CopyPlan 'C:\' 'D:\' $sourceProfile | Where-Object { $_.From -like 'C:\*' -and (!$_.Optional -or (Test-Path -LiteralPath $_.From)) })
  $cMigrationBytes = Get-CopyBudget $cPlan.From
  New-Item -ItemType Directory -Path $kit | Out-Null
  Copy-Item -LiteralPath "$PSScriptRoot\restore-arch-enrollment.ps1", "$PSScriptRoot\restore-arch-migration.ps1", "$PSScriptRoot\recovery-catalog.ps1", "$PSScriptRoot\Restore-Arch.cmd", "$PSScriptRoot\Restore-Full-PC.cmd.in", "$PSScriptRoot\verify-restored-arch.ps1", "$PSScriptRoot\guest-witnesses.sha256", "$PSScriptRoot\..\doc\wsl-recovery.md", "$PSScriptRoot\..\doc\wsl-backup-size.md" -Destination $kit
  $witness = [ordered]@{
    bootstrap = (Get-FileHash -LiteralPath $bootstrap).Hash
    wslconfig = (Get-FileHash -LiteralPath "$env:USERPROFILE\.wslconfig").Hash
    slots = (Get-FileHash -LiteralPath "$meta\slots.bin").Hash
    enrollment = (Get-FileHash -LiteralPath "$meta\store.json").Hash
    ready = (Get-FileHash -LiteralPath "$store\ready.json").Hash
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
  $receipt = [ordered]@{ schema=1; machine=$env:COMPUTERNAME; sourceMachineId=(Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Cryptography').MachineGuid;
    profile=$sourceProfile; kitId=$kitId; volumeIds=$volumeIds; sourceUsedBytes=$used; bootAllowanceBytes=$bootAllowance;
    targetUsedDeltaBytes=([int64]$volume.SizeRemaining - (Get-Volume -DriveLetter $Target[0]).SizeRemaining);
    cMigrationBytes=$cMigrationBytes; optionalFiles=@($cPlan | Where-Object { $_.Optional } | ForEach-Object { $_.Optional });
    dUsed=[int64](($sourceVolumes | Where-Object DriveLetter -eq D).Size - ($sourceVolumes | Where-Object DriveLetter -eq D).SizeRemaining) }
  Publish-RecoveryKit $Target $image $kit $publishedKit $receipt
} finally {
  foreach ($handle in $handles) { $handle.Dispose() }
  Write-Host 'When ready, start the enabled Arch online storage task before starting Arch again.'
}
