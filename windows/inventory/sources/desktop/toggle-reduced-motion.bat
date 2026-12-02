<# : double-click runs the batch part, which re-runs the whole file in PowerShell
@echo off
powershell -NoProfile -ExecutionPolicy Bypass -Command "iex ([IO.File]::ReadAllText('%~f0'))"
pause
exit /b
#>
$ErrorActionPreference = 'Stop'

Add-Type -Namespace Win32 -Name SPI -MemberDefinition @'
[DllImport("user32.dll")] public static extern bool SystemParametersInfo(uint uiAction, uint uiParam, ref int pvParam, uint fWinIni);
[DllImport("user32.dll")] public static extern bool SystemParametersInfo(uint uiAction, uint uiParam, IntPtr pvParam, uint fWinIni);
[StructLayout(LayoutKind.Sequential)] public struct ANIMATIONINFO { public uint cbSize; public int iMinAnimate; }
[DllImport("user32.dll")] public static extern bool SystemParametersInfo(uint uiAction, uint uiParam, ref ANIMATIONINFO pvParam, uint fWinIni);
'@

$cur = 1
[void][Win32.SPI]::SystemParametersInfo(0x1042, 0, [ref]$cur, 0)
$on = $cur -eq 0

# the exact masks Settings writes for Animation effects on and off
if ($on) {
  $mask = '9e3e078012000000'
  $animate = 1
} else {
  $mask = '9012038010000000'
  $animate = 0
}

# these SPI_SET actions take the value in pvParam itself, a pointer would read as TRUE
$value = [IntPtr][int]$on
foreach ($action in 0x1043, 0x1003, 0x1005, 0x1007) {
  [void][Win32.SPI]::SystemParametersInfo($action, 0, $value, 3)
}

$ai = New-Object Win32.SPI+ANIMATIONINFO
$ai.cbSize = 8
$ai.iMinAnimate = $animate
[void][Win32.SPI]::SystemParametersInfo(0x49, 8, [ref]$ai, 3)

# last, so the canonical mask wins over the per-action bits SPI just persisted
reg add 'HKCU\Control Panel\Desktop' /v UserPreferencesMask /t REG_BINARY /d $mask /f | Out-Null

if ($on) { 'Animation effects: on (reduced motion off)' } else { 'Animation effects: off (reduced motion on)' }
