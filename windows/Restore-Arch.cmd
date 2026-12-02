@echo off
setlocal DisableDelayedExpansion
set "ARCH_MIGRATE=%~dp0restore-arch-migration.ps1"
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -Command "$ErrorActionPreference='Stop'; $sid=[Security.Principal.WindowsIdentity]::GetCurrent().User.Value; $p=Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') -Verb RunAs -Wait -PassThru -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -File '+[char]34+$env:ARCH_MIGRATE+[char]34+' -OwnerSid '+$sid); exit $p.ExitCode"
set "rc=%errorlevel%"
if not "%rc%"=="0" echo Recovery did not complete. Check "%TEMP%\arch-migration-*.log" and keep the source image intact.
pause
exit /b %rc%
