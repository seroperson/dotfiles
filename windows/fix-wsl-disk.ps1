# Save work and finish jobs in every WSL distro before manual VHDX maintenance stops them
param([string]$Path = 'D:\WSL\archlinux\ext4.vhdx')
$layout = & (Join-Path $PSScriptRoot 'wsl-disk-layout.ps1') -Path $Path
if ($layout -cne 'conventional') { throw 'Legacy VHDX maintenance refused: root storage is enrolled or unverified' }
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
  Start-Process powershell.exe -Verb RunAs -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" -Path `"$Path`""
  return
}
Write-Host "This stops WSL (all distros) for a moment and compacts the NTFS metadata of $Path." -ForegroundColor Yellow
wsl --shutdown
if ($LASTEXITCODE -ne 0) { throw "WSL shutdown failed ($LASTEXITCODE)" }
fsutil file optimizeMetadata /A $Path
if ($LASTEXITCODE -ne 0) { throw "Metadata optimization failed ($LASTEXITCODE)" }
Write-Host ''
& (Join-Path $PSScriptRoot 'check-wsl-disk.ps1') -Path $Path
Write-Host ''
if ($LASTEXITCODE -ne 0) { throw "Disk health check needs attention ($LASTEXITCODE)" }
Read-Host 'Done. Press Enter to close'
