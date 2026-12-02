#Requires -Version 5.1
$ErrorActionPreference = 'Stop'
$env:WSL_UTF8 = '1'
$meta = Join-Path $env:LOCALAPPDATA 'WSL-Recovery\Arch-online-storage'
$witness = Get-Content -Raw -LiteralPath "$PSScriptRoot\source-hashes.json" | ConvertFrom-Json
if ((Get-FileHash -LiteralPath "$meta\store.json").Hash -ne $witness.enrollment -or
    (Get-FileHash -LiteralPath "$env:USERPROFILE\.wslconfig").Hash -ne $witness.wslconfig) { throw 'Windows enrollment or .wslconfig differs from the captured source' }
if ((Get-ScheduledTask -TaskName 'Arch online storage' -TaskPath '\').State -ne 'Running') { throw 'Storage task not running; refusing to boot Arch' }
$spec = Get-Content -LiteralPath "$meta\store.json" -Raw | ConvertFrom-Json
$uuid = (wsl.exe -d archlinux --exec findmnt -nro UUID / | Out-String).Trim()
if ($LASTEXITCODE -ne 0 -or $uuid -ine $spec.filesystem_uuid) { throw 'Restored Arch did not boot the enrolled filesystem' }
$user = (wsl.exe -d archlinux --exec id -un | Out-String).Trim()
if ($LASTEXITCODE -ne 0 -or $user -cne 'seroperson') { throw 'Wrong restored Arch login user' }
foreach ($unit in 'arch-online-reconnect.service','arch-online-reclaim.timer') {
  wsl.exe -d archlinux --exec systemctl is-active --quiet $unit
  if ($LASTEXITCODE -ne 0) { throw "Inactive guest unit: $unit" }
}
$expected = @(Get-Content -LiteralPath "$PSScriptRoot\guest-witnesses.sha256")
$actual = @(wsl.exe -d archlinux --exec /usr/bin/sha256sum /usr/bin/bash /usr/local/libexec/arch-storage-queue.sh /home/seroperson/.dotfiles/flake.lock)
if ($LASTEXITCODE -ne 0 -or $expected.Count -ne 3 -or $actual.Count -ne 3 -or (Compare-Object $expected $actual -CaseSensitive)) { throw 'Restored guest file checksums differ from the staged source witnesses' }
Write-Host 'Verified Windows enrollment and task, Arch UUID and user, guest services and all three file witnesses.'
