$ErrorActionPreference = 'Stop'
$dir = $PSScriptRoot
Start-Transcript -Path (Join-Path $dir 'disable-updates.log') -Force | Out-Null
try {
    $backup = Join-Path $dir 'backup'
    New-Item -ItemType Directory -Force -Path $backup | Out-Null
    $keys = [ordered]@{
        'wu-policy'   = 'HKLM\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate'
        'wu-ux'       = 'HKLM\SOFTWARE\Microsoft\WindowsUpdate\UX\Settings'
        'store-own'   = 'HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsStore\WindowsUpdate'
        'store-state' = 'HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\InstallService\State'
    }
    # a rerun keeps the first backup, the one taken before anything was disabled
    foreach ($name in $keys.Keys) {
        $file = Join-Path $backup "$name.reg"
        if (-not (Test-Path $file)) {
            & reg.exe export $keys[$name] $file /y | Out-Null
            Write-Output "backup $($keys[$name]) -> $file"
        }
    }

    # New-Item -Force on an existing registry key would wipe its values
    function Set-Reg($path, $name, $value, $type) {
        if (-not (Test-Path $path)) { New-Item -Path $path -Force | Out-Null }
        New-ItemProperty -Path $path -Name $name -Value $value -PropertyType $type -Force | Out-Null
        Write-Output ("set {0}\{1} = {2}" -f $path, $name, $value)
    }

    $days = 7300
    $now = (Get-Date).ToUniversalTime()
    $start = $now.ToString('yyyy-MM-ddTHH:mm:ssZ')
    $until = $now.AddDays($days).ToString('yyyy-MM-ddTHH:mm:ssZ')

    $ux = 'HKLM:\SOFTWARE\Microsoft\WindowsUpdate\UX\Settings'
    Set-Reg $ux 'FlightSettingsMaxPauseDays' $days DWord
    Set-Reg $ux 'PauseUpdatesStartTime' $start String
    Set-Reg $ux 'PauseUpdatesExpiryTime' $until String
    Set-Reg $ux 'PauseFeatureUpdatesStartTime' $start String
    Set-Reg $ux 'PauseFeatureUpdatesEndTime' $until String
    Set-Reg $ux 'PauseQualityUpdatesStartTime' $start String
    Set-Reg $ux 'PauseQualityUpdatesEndTime' $until String

    $wu = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate'
    Set-Reg "$wu\AU" 'NoAutoUpdate' 1 DWord
    Set-Reg $wu 'ExcludeWUDriversInQualityUpdate' 1 DWord

    Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\WindowsStore' 'AutoDownload' 2 DWord
    Set-Reg 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsStore\WindowsUpdate' 'AutoDownload' 2 DWord
    try {
        $storeUntil = $now.AddDays($days).ToLocalTime().ToString('yyyy-MM-ddTHH:mm:sszzz')
        Set-Reg 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\InstallService\State' 'AutoUpdatePauseEndTime' $storeUntil String
    } catch {
        Write-Output "store pause not set: $($_.Exception.Message)"
    }

    Set-Reg 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Lxss\MSI' 'AutoUpgradeViaMsix' 0 DWord
    Write-Output 'done'
} finally {
    Stop-Transcript | Out-Null
}
