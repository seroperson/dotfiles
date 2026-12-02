# The registered filename alone cannot distinguish the live root from its bootstrap
param([string]$Path = 'D:\WSL\archlinux\ext4.vhdx', [switch]$FromGuest)
$ErrorActionPreference = 'Stop'
if ($Path -ine 'D:\WSL\archlinux\ext4.vhdx') { throw "Not the conventional Arch VHDX: $Path" }
if ($FromGuest -and (Get-Location).ProviderPath -notmatch '^\\\\wsl(?:\.localhost|\$)\\archlinux\\?$') {
  throw 'Cannot identify the calling Arch WSL registration'
}
$entries = @(Get-ChildItem -LiteralPath 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Lxss' |
  Get-ItemProperty | Where-Object { $_.DistributionName -eq 'archlinux' })
if ($entries.Count -ne 1 -or $entries[0].Version -ne 2 -or
    ($entries[0].BasePath -replace '^\\\\\?\\', '') -ine 'D:\WSL\archlinux' -or
    $entries[0].VhdFileName -ine 'ext4.vhdx' -or -not (Test-Path -LiteralPath $Path -PathType Leaf)) {
  throw 'Cannot verify the registered Arch VHDX'
}
$data = 'D:\WSL\Arch-online-storage'
$recovery = Join-Path $env:LOCALAPPDATA 'WSL-Recovery\Arch-online-storage'
if (-not (Test-Path -LiteralPath $env:LOCALAPPDATA -PathType Container)) { throw 'Cannot check Windows recovery state' }
if ((Test-Path -LiteralPath $data) -or (Test-Path -LiteralPath $recovery)) {
  # Either directory alone may be left by a partially completed migration
  if (-not (Test-Path -LiteralPath $recovery -PathType Container)) { throw 'Incomplete Arch online storage recovery state' }
  $id = (Get-Content -LiteralPath "$data\migration-id" -Raw).Trim()
  $ready = Get-Content -LiteralPath "$data\ready.json" -Raw | ConvertFrom-Json
  if ($id -cnotmatch '^arch-store-[0-9a-f]{32}$' -or $ready.identity -isnot [string] -or $ready.identity -cne $id) { throw 'Arch online storage identity mismatch' }
  'enrolled'
} else {
  if (Get-ScheduledTask -TaskPath '\' | Where-Object TaskName -eq 'Arch online storage') { throw 'Arch storage task exists without its store' }
  'conventional'
}
