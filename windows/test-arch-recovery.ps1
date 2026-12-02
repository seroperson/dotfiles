$ErrorActionPreference = 'Stop'
$backup = Join-Path $PSScriptRoot 'backup-arch-host.ps1'
$restore = Join-Path $PSScriptRoot 'restore-arch-enrollment.ps1'
function Expect-Error([scriptblock]$Action, [string]$Pattern) {
  try { & $Action } catch { if ($_.Exception.Message -like $Pattern) { return }; throw }
  throw "Expected refusal: $Pattern"
}

function wsl.exe { throw 'Unexpected WSL invocation' }
function Get-ChildItem { $fixture.distros }
function Get-ItemProperty { process { [pscustomobject]@{ DistributionName = $_ } } }
function wbadmin.exe { throw 'Unexpected image write' }
function Register-ScheduledTask { throw 'Unexpected task registration' }
function Get-ScheduledTask { $fixture.tasks }
function Get-Partition($DriveLetter, $DiskNumber) {
  if ($null -ne $DiskNumber) { return [pscustomobject]@{ IsBoot = $false; IsSystem = $fixture.efiOnTarget } }
  if ($DriveLetter -contains 'C') { return [pscustomobject]@{ DiskNumber = 1 }, [pscustomobject]@{ DiskNumber = 0 } }
  [pscustomobject]@{ DiskNumber = $fixture.diskNumber; IsBoot = $false; IsSystem = $false }
}
function Get-Disk { [pscustomobject]@{ BusType = 'USB' } }
function Get-BitLockerVolume { [pscustomobject]@{ ProtectionStatus = $fixture.protection; VolumeStatus = 'FullyEncrypted' } }
function Get-Volume { [pscustomobject]@{ FileSystem = 'NTFS'; Size = 3TB; SizeRemaining = 2TB } }
function Get-Content($LiteralPath, [switch]$Raw) {
  if ($LiteralPath -like '*migration-id') { return 'arch-store-fixture' }
  if ($LiteralPath -like '*ready.json' -and $fixture.badSeal) { return $fixture.badSeal }
  if ($LiteralPath -like '*store.json' -or $LiteralPath -like '*ready.json') {
    return '{"directory":"D:\\WSL\\Arch-online-storage","identity":"arch-store-fixture","filesystem_uuid":"fixture"}'
  }
  if ($LiteralPath -like '*source-hashes.json') { return '{"bootstrap":"other"}' }
  throw "Unexpected read: $LiteralPath"
}
function Get-Item { [pscustomobject]@{ Length = 32 } }
function Test-Path($LiteralPath, $PathType) { $PathType -eq 'Leaf' -or ($LiteralPath -like 'HKCU:*' -and $fixture.distros.Count -gt 0) }
function Get-FileHash { [pscustomobject]@{ Hash = 'fixture' } }

$fixture = @{}
$letter = (90..70 | ForEach-Object { [string][char]$_ } | Where-Object { !(Get-PSDrive -Name $_ -ErrorAction SilentlyContinue) })[0]
New-PSDrive -Name $letter -PSProvider FileSystem -Root $env:TEMP | Out-Null
try {
  $target = "${letter}:"
  $fixture.diskNumber = 1
  Expect-Error { & $backup -Target 'D:' -Create } '*separate external*'
  Expect-Error { & $backup -Target $target -Create } '*share a physical disk*'
  $fixture.diskNumber = 2
  $fixture.efiOnTarget = $true
  Expect-Error { & $backup -Target $target -Create } '*share a physical disk*'
  $fixture.efiOnTarget = $false
  $fixture.protection = 'Off'
  Expect-Error { & $backup -Target $target -Create } '*BitLocker*'
  $fixture.protection = 'On'
  $fixture.tasks = [pscustomobject]@{ TaskName = 'Arch online storage'; State = 'Running' }
  foreach ($seal in '{"identity":"ARCH-store-fixture","filesystem_uuid":"fixture"}', '{"identity":"arch-store-fixture","filesystem_uuid":"other"}') {
    $fixture.badSeal = $seal
    Expect-Error { & $backup -Target $target -Create } '*Inconsistent enrolled storage*'
  }
  $fixture.badSeal = $null
  & $backup -Target $target
  $fixture.distros = 'archlinux'
  Expect-Error { & $restore -Register } '*existing archlinux*'
  $fixture.distros = @()
  Expect-Error { & $restore -Register } '*existing storage task*'
  $fixture.tasks = [pscustomobject]@{ TaskName = 'WSL disk health check'; State = 'Ready' }
  Expect-Error { & $restore -Register } '*Disable legacy*'
  $fixture.tasks = @()
  & $restore
  Expect-Error { & $restore -Register } '*Wrong recovery copy*'
} finally { Remove-PSDrive -Name $letter }
Write-Host 'Arch recovery preflight and refusal tests passed'
