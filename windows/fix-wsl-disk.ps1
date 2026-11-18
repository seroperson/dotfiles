# One-click fix for the WSL disk's NTFS fragment metadata: stops WSL, compacts the metadata, shows the result.
# Moves no data; safe to run any time. Asks for admin (UAC) because fsutil optimizeMetadata needs it.
param([string]$Path = 'D:\WSL\archlinux\ext4.vhdx')
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
  Start-Process powershell.exe -Verb RunAs -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" -Path `"$Path`""
  return
}
Write-Host "This stops WSL (all distros) for a moment and compacts the NTFS metadata of $Path." -ForegroundColor Yellow
wsl --shutdown
fsutil file optimizeMetadata /A $Path
Write-Host ''
& (Join-Path $PSScriptRoot 'check-wsl-disk.ps1') -Path $Path
Write-Host ''
Read-Host 'Done. Press Enter to close'
