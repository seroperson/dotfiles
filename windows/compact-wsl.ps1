#Requires -RunAsAdministrator
# TRIM inside the guest only frees blocks for reuse within the vhdx; returning
# space to NTFS needs the VM stopped and an explicit offline compaction
[CmdletBinding()]
param(
  [string]$Distro = 'archlinux',
  [string]$VhdxPath = "$env:LOCALAPPDATA\wsl\{e46624b9-ac1d-4a12-b038-d2837a433879}\ext4.vhdx"
)

$ErrorActionPreference = 'Stop'

if (-not (Test-Path $VhdxPath)) {
  throw "vhdx not found at $VhdxPath"
}

$before = (Get-Item $VhdxPath).Length

wsl.exe --shutdown
do {
  Start-Sleep -Seconds 2
  $running = (wsl.exe --list --verbose) -match '\bRunning\b'
} while ($running)

if (Get-Command Optimize-VHD -ErrorAction SilentlyContinue) {
  Optimize-VHD -Path $VhdxPath -Mode Full
} else {
  $script = @"
select vdisk file="$VhdxPath"
attach vdisk readonly
compact vdisk
detach vdisk
exit
"@
  $tmp = [System.IO.Path]::GetTempFileName()
  Set-Content -Path $tmp -Value $script -Encoding ASCII
  diskpart.exe /s $tmp
  Remove-Item $tmp
}

$after = (Get-Item $VhdxPath).Length
$freed = [math]::Round(($before - $after) / 1GB, 1)
Write-Host "reclaimed $freed GiB (before $([math]::Round($before/1GB,1)) GiB, after $([math]::Round($after/1GB,1)) GiB)"
