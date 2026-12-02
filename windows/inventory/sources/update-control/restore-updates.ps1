$ErrorActionPreference = 'Stop'
$dir = $PSScriptRoot
Start-Transcript -Path (Join-Path $dir 'restore-updates.log') -Force | Out-Null
try {
    $added = [ordered]@{
        'HKLM:\SOFTWARE\Microsoft\WindowsUpdate\UX\Settings'                         = 'FlightSettingsMaxPauseDays', 'PauseUpdatesStartTime', 'PauseUpdatesExpiryTime', 'PauseFeatureUpdatesStartTime', 'PauseFeatureUpdatesEndTime', 'PauseQualityUpdatesStartTime', 'PauseQualityUpdatesEndTime'
        'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU'                 = @('NoAutoUpdate')
        'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate'                    = @('ExcludeWUDriversInQualityUpdate')
        'HKLM:\SOFTWARE\Policies\Microsoft\WindowsStore'                             = @('AutoDownload')
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsStore\WindowsUpdate' = @('AutoDownload')
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\InstallService\State'       = @('AutoUpdatePauseEndTime')
        'HKLM:\Software\Microsoft\Windows\CurrentVersion\Lxss\MSI'                   = @('AutoUpgradeViaMsix')
    }
    foreach ($path in $added.Keys) {
        foreach ($name in $added[$path]) {
            if ($null -ne (Get-ItemProperty -Path $path -Name $name -ErrorAction SilentlyContinue)) {
                Remove-ItemProperty -Path $path -Name $name
                Write-Output "removed $path\$name"
            }
        }
    }
    # puts back what these keys held before disable-updates.ps1, such as the Store's own AutoDownload=4
    $backup = Join-Path $dir 'backup'
    $failed = 0
    if (Test-Path $backup) {
        Get-ChildItem $backup -Filter *.reg | ForEach-Object {
            & reg.exe import $_.FullName 2>$null
            if ($LASTEXITCODE -eq 0) { Write-Output "restored $($_.Name)" } else { $failed++; Write-Output "FAILED to restore $($_.Name)" }
        }
        # the next disable-updates.ps1 run then backs up the settings as they are at that time
        if ($failed -eq 0) { Remove-Item $backup -Recurse -Force }
    }
    Write-Output 'done'
} finally {
    Stop-Transcript | Out-Null
}
