# Runs virtual-desktops.ahk with UI Access at every logon, so Win+Ctrl+Left/Right keep working over games, elevated ones included

$ErrorActionPreference = 'Stop'
$elevated = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
trap {
  Write-Host "virtual-desktops: $_" -ForegroundColor Red
  if ($elevated) { Read-Host 'Press Enter to close' | Out-Null }
  exit 1
}

$Name = 'virtual-desktops'
$Dir = Join-Path $env:ProgramFiles $Name
# as admin, VirtualDesktopAccessor cannot reach Explorer, while UI Access still reaches elevated games
$Ahk = "$env:ProgramFiles\AutoHotkey\v2\AutoHotkey64_UIA.exe"
$Shortcut = Join-Path ([Environment]::GetFolderPath('Startup')) "$Name.lnk"
$DllUrl = 'https://github.com/Ciantic/VirtualDesktopAccessor/releases/download/2024-12-16-windows11/VirtualDesktopAccessor.dll'
$DllSha256 = '8740C572A1C000E3B87FFEB1E4C397EAE9AF3BD4A2ABDC3BCFFACAB4493F8FF5'

if (-not $elevated) {
  # the elevated copy runs from %TEMP%, as an elevated process may not see the \\wsl.localhost share
  $stage = Join-Path $env:TEMP $Name
  New-Item -ItemType Directory -Force $stage | Out-Null
  Copy-Item $PSCommandPath, (Join-Path $PSScriptRoot "$Name.ahk") $stage -Force
  $p = Start-Process powershell -Verb RunAs -Wait -PassThru -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$stage\$Name.ps1`""
  if ($p.ExitCode -ne 0) { exit $p.ExitCode }
  # from here, not the elevated half, or the script would inherit admin
  Start-Process $Shortcut
  Write-Host "virtual-desktops: running from $Dir, started at every logon by $Shortcut" -ForegroundColor Green
  exit 0
}

if (-not (Test-Path $Ahk)) {
  winget install --id AutoHotkey.AutoHotkey --exact --silent --accept-package-agreements --accept-source-agreements
  if ($LASTEXITCODE -ne 0) { throw "winget install AutoHotkey.AutoHotkey failed with exit code $LASTEXITCODE" }
  if (-not (Test-Path $Ahk)) { throw "AutoHotkey installed, but not at $Ahk" }
}

# a running script holds the DLL open
Get-CimInstance Win32_Process -Filter "Name LIKE 'AutoHotkey%'" | Where-Object CommandLine -like "*$Name.ahk*" |
  ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
New-Item -ItemType Directory -Force $Dir | Out-Null
Copy-Item (Join-Path $PSScriptRoot "$Name.ahk") $Dir -Force

$dll = Join-Path $Dir 'VirtualDesktopAccessor.dll'
if (-not (Test-Path $dll) -or (Get-FileHash $dll).Hash -ne $DllSha256) {
  Invoke-WebRequest -UseBasicParsing $DllUrl -OutFile "$dll.download"
  if ((Get-FileHash "$dll.download").Hash -ne $DllSha256) {
    Remove-Item "$dll.download"
    throw "$DllUrl does not match the pinned SHA256"
  }
  Move-Item "$dll.download" $dll -Force
}

# UIA exes start only through ShellExecute, which a Startup shortcut uses and Task Scheduler does not
$link = (New-Object -ComObject WScript.Shell).CreateShortcut($Shortcut)
$link.TargetPath = $Ahk
$link.Arguments = "`"$Dir\$Name.ahk`""
$link.Save()
