#Requires -Version 5.1
#Requires -RunAsAdministrator
param([Parameter(Mandatory)][string]$OwnerSid)
$ErrorActionPreference = 'Stop'
$env:WSL_UTF8 = '1'

function Assert-Receipt($Receipt) {
  if ($Receipt.schema -ne 1 -or $Receipt.machine -notmatch '^[A-Za-z0-9][A-Za-z0-9-]{0,62}$' -or
      $Receipt.profile -notmatch '^[\w .-]+$' -or $Receipt.profile.Trim() -ne $Receipt.profile -or $Receipt.profile.EndsWith('.') -or
      $Receipt.folder -notmatch '^Backup \d{4}-\d\d-\d\d \d{6}$' -or
      @($Receipt.images).Count -lt 3 -or [int64]$Receipt.cMigrationBytes -le 0 -or [int64]$Receipt.dUsed -le 0) { throw 'Invalid or incomplete backup receipt' }
  if (@($Receipt.volumeIds).Count -ne 3) { throw 'Missing C:, D: or EFI volume identity' }
  foreach ($id in $Receipt.volumeIds) { $null = [guid]::Parse($id) }
  $null = [guid]::Parse($Receipt.kitId)
  $null = [guid]::Parse($Receipt.sourceMachineId)
  $names = @{}
  foreach ($image in $Receipt.images) {
    if ($image.Name -notmatch '^[a-z0-9{}_ -]+\.vhdx?$' -or [int64]$image.Length -le 0 -or $names.ContainsKey($image.Name)) { throw 'Invalid or duplicate volume image' }
    $names[$image.Name] = $true
  }
}

function New-PrivateDirectory([string]$Path) {
  $acl = New-Object Security.AccessControl.DirectorySecurity
  $acl.SetAccessRuleProtection($true,$false)
  foreach ($sid in $OwnerSid, 'S-1-5-18', 'S-1-5-32-544') {
    $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new([Security.Principal.SecurityIdentifier]::new($sid),'FullControl','ContainerInherit,ObjectInherit','None','Allow'))
  }
  [IO.Directory]::CreateDirectory($Path,$acl) | Out-Null
}

function Copy-ImageTree($Entry) {
  if (Test-Path -LiteralPath $Entry.To) { throw "Refusing existing destination: $($Entry.To)" }
  if ($Entry.Private) { New-PrivateDirectory $Entry.To }
  $options = @('/B','/SPARSE:Y','/COPY:DAT','/DCOPY:DAT','/XJ','/R:0','/W:0','/NFL','/NDL','/NP')
  if ($Entry.File) {
    $dir = Split-Path -Parent $Entry.To
    [IO.Directory]::CreateDirectory($dir) | Out-Null
    & robocopy.exe (Split-Path -Parent $Entry.From) $dir (Split-Path -Leaf $Entry.From) @options | Out-Host
  } else {
    & robocopy.exe $Entry.From $Entry.To /E @options | Out-Host
  }
  if ($LASTEXITCODE -ge 8 -or !(Test-Path -LiteralPath $Entry.To)) { throw "Copy failed: $($Entry.To) (robocopy $LASTEXITCODE)" }
}

function Assert-NewPath([string]$Path) {
  if (Test-Path -LiteralPath $Path) { throw "Would overwrite $Path; use a clean destination" }
  for ($dir = [IO.DirectoryInfo]::new((Split-Path -Parent $Path)); $dir; $dir = $dir.Parent) {
    if ($dir.Exists -and ($dir.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw "Refusing redirected destination: $dir" }
  }
}

function Find-ImageRoot($Roots, [string]$Witness, [string]$Expected) {
  if ($Expected -notmatch '^[a-f0-9]{64}$') { throw 'Missing source witness hash' }
  $scratch = Join-Path $env:TEMP ([guid]::NewGuid().ToString())
  New-PrivateDirectory $scratch
  $name = Split-Path -Leaf $Witness
  $file = Join-Path $scratch $name
  $found = @()
  try {
    foreach ($root in $Roots) {
      $from = Split-Path -Parent (Join-Path $root $Witness)
      robocopy.exe $from $scratch $name /B /COPY:DAT /XJ /R:0 /W:0 /NP | Out-Null
      if ($LASTEXITCODE -lt 8 -and (Test-Path -LiteralPath $file) -and (Get-FileHash -LiteralPath $file).Hash -eq $Expected) { $found += $root }
      if (Test-Path -LiteralPath $file) { Remove-Item -LiteralPath $file -Force }
    }
  } finally { Remove-Item -LiteralPath $scratch -Recurse -Force }
  if ($found.Count -ne 1) { throw "Cannot identify one read-only source volume for $Witness" }
  $found[0]
}

function Restore-ImageSet($Set, [string]$Folder, $Witness) {
  $roots = @()
  $attached = @()
  $mountDirs = @()
  try {
    foreach ($image in $set.images) {
      $file = Get-Item -LiteralPath (Join-Path $folder $image.Name)
      if ($file.Length -ne $image.Length -or (Get-DiskImage -ImagePath $file.FullName).Attached) { throw "Image incomplete or already mounted: $file" }
      $mounted = Mount-DiskImage -ImagePath $file.FullName -Access ReadOnly -PassThru
      $attached += $file.FullName
      if (!(Get-Disk -Number $mounted.Number).IsReadOnly) { throw "Image is not read-only: $file" }
      foreach ($vol in @(Get-Volume -DiskImage $mounted)) {
        if ($vol.DriveLetter -match '^[A-Z]$') { $roots += "$($vol.DriveLetter):\" }
        elseif ($vol.FileSystemType -eq 'NTFS') {
          $null = Get-VolumeGuid $vol
          $dir = Join-Path $env:TEMP ([guid]::NewGuid().ToString())
          [IO.Directory]::CreateDirectory($dir) | Out-Null
          & mountvol.exe $dir $vol.Path | Out-Host
          if ($LASTEXITCODE -ne 0) { [IO.Directory]::Delete($dir); throw 'Cannot mount the read-only NTFS source volume' }
          $mountDirs += $dir
          $roots += $dir
        }
      }
    }
    $c = Find-ImageRoot $roots "Users\$($set.profile)\AppData\Local\WSL-Recovery\Arch-online-storage\store.json" $witness.enrollment
    $d = Find-ImageRoot $roots 'WSL\Arch-online-storage\ready.json' $witness.ready
    if ($c -eq $d) { throw 'Expected different source volumes' }
    $plan = @(Get-CopyPlan $c $d $set.profile | Where-Object { !$_.Optional -or $_.Optional -in $set.optionalFiles })
    foreach ($entry in $plan) { Assert-NewPath $entry.To }
    foreach ($entry in $plan) { Copy-ImageTree $entry }
  } finally {
    foreach ($dir in $mountDirs) {
      & mountvol.exe $dir /D | Out-Host
      if ($LASTEXITCODE -eq 0) { [IO.Directory]::Delete($dir) } else { Write-Warning "Could not remove image mount at $dir" }
    }
    foreach ($file in $attached) { Dismount-DiskImage -ImagePath $file -ErrorAction Continue | Out-Null }
  }
}

function Start-EnrolledWorker([string]$Identity) {
  $directory = Join-Path $env:LOCALAPPDATA 'WSL-Recovery\Arch-online-storage'
  $path = Join-Path $directory 'worker.log'
  if (Test-Path -LiteralPath $path) { Move-Item -LiteralPath $path -Destination (Join-Path $directory ('worker.pre-restore-' + [guid]::NewGuid() + '.log')) }
  $watch = [IO.FileSystemWatcher]::new($directory,'worker.log')
  $deadline = [Diagnostics.Stopwatch]::StartNew()
  try {
    Start-ScheduledTask -TaskName 'Arch online storage' -TaskPath '\'
    while ($deadline.Elapsed.TotalMinutes -lt 15) {
      if ((Test-Path -LiteralPath $path) -and
          (Get-Content -LiteralPath $path -Tail 3 | Where-Object { $_.EndsWith(" INFO Storage worker ready for $Identity") }) -and
          (Get-ScheduledTask -TaskName 'Arch online storage' -TaskPath '\').State -eq 'Running') { return }
      $null = $watch.WaitForChanged([IO.WatcherChangeTypes]::All,1000)
    }
    throw 'No fresh worker readiness message after 15 minutes. Leaving Arch stopped; inspect the restored worker log'
  } finally { $watch.Dispose() }
}

function Invoke-Migration {
  if ([Security.Principal.WindowsIdentity]::GetCurrent().User.Value -ne $OwnerSid) { throw 'Elevate as the intended new Windows account, not another administrator' }
  $set = Get-Content -LiteralPath "$PSScriptRoot\image-set.json" -Raw | ConvertFrom-Json
  Assert-Receipt $set
  if ($set.sourceMachineId -eq (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Cryptography').MachineGuid) { throw 'Refusing to restore onto the source Windows installation' }
  $drive = [IO.Path]::GetPathRoot($PSScriptRoot)
  if ($drive -notmatch '^[A-Z]:\\$' -or $drive -in 'C:\','D:\' -or $env:SystemDrive -ne 'C:') { throw 'Expected independent local backup media and a C: Windows installation' }
  if ((Get-Content -Raw -LiteralPath (Join-Path $drive 'arch-recovery-media.id')).Trim() -cne $set.kitId) { throw 'Wrong backup kit or image volume' }
  if ((Get-Partition -DriveLetter $drive[0]).DiskNumber -in (Get-Partition -DriveLetter C,D).DiskNumber) { throw 'Backup and destination share a disk' }
  . "$PSScriptRoot\recovery-catalog.ps1"
  if ((Get-VerifiedVersion $drive.Substring(0,2) $set.machine $set.volumeIds) -cne $set.version) { throw 'Catalog no longer matches the captured version' }
  $dVolume = Get-Volume -DriveLetter D
  if ($dVolume.FileSystem -ne 'NTFS' -or $dVolume.AllocationUnitSize -ne 4096 -or $dVolume.SizeRemaining -lt ([int64]$set.dUsed + 24GB)) { throw 'Provide an adequately sized NTFS D: with 4 KiB clusters' }
  if ((Get-Volume -DriveLetter C).SizeRemaining -lt ([int64]$set.cMigrationBytes + 5GB)) { throw 'Insufficient C: space for the Windows components plus headroom' }
  $lxss = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Lxss'
  if ((Test-Path -LiteralPath $lxss) -and @(Get-ChildItem -LiteralPath $lxss | Where-Object { $_.PSChildName -as [guid] }).Count) { throw 'Refusing an account with existing WSL registrations' }
  $tasks = @(Get-ScheduledTask -TaskPath '\')
  if ('Arch online storage' -in $tasks.TaskName -or ($tasks | Where-Object { $_.TaskName -eq 'WSL disk health check' -and $_.State -ne 'Disabled' })) { throw 'Existing WSL storage task or active legacy maintenance' }
  Assert-NewPath 'D:\WSL'
  $shortcut = Join-Path ([Environment]::GetFolderPath('Startup')) 'virtual-desktops.lnk'
  $hasDesktops = 'virtual-desktops' -in $set.optionalFiles -and 'AutoHotkey' -in $set.optionalFiles
  if ($hasDesktops) { Assert-NewPath $shortcut }
  if ((robocopy.exe /? | Out-String) -notmatch '/SPARSE') { throw 'This Windows robocopy does not support sparse files' }
  if ((Read-Host 'Use trusted recovery media on an isolated destination. Type RESTORE to copy Arch and its Windows integrations') -cne 'RESTORE') { throw 'Cancelled' }
  wsl.exe --status | Out-Host
  if ($LASTEXITCODE -ne 0) {
    wsl.exe --install --no-distribution | Out-Host
    if ($LASTEXITCODE -notin 0,3010) { throw 'WSL installation failed' }
    throw 'WSL installation requested. Reboot if required and run Restore-Arch.cmd again; no image files copied yet'
  }
  $versionPattern = '\d+\.\d+\.\d+(?:\.\d+)?(?:-\d+)?'
  $sourceVersion = @([regex]::Matches((Get-Content -Raw -LiteralPath "$PSScriptRoot\wsl-version.txt"), $versionPattern) | ForEach-Object Value | Select-Object -First 2)
  $versionText = (wsl.exe --version | Out-String) -replace "`0", ''
  $targetVersion = @([regex]::Matches($versionText, $versionPattern) | ForEach-Object Value | Select-Object -First 2)
  if ($LASTEXITCODE -ne 0 -or $sourceVersion.Count -ne 2 -or ($sourceVersion -join '/') -ne ($targetVersion -join '/')) { throw "Install the recorded WSL release and kernel ($sourceVersion) before copying the enrolled boot filesystem" }
  $folder = Join-Path $drive "WindowsImageBackup\$($set.machine)\$($set.folder)"
  $witness = Get-Content -LiteralPath "$PSScriptRoot\source-hashes.json" -Raw | ConvertFrom-Json
  Restore-ImageSet $set $folder $witness
  & "$PSScriptRoot\restore-arch-enrollment.ps1" -Register
  if ($hasDesktops) {
    $link = (New-Object -ComObject WScript.Shell).CreateShortcut($shortcut)
    $link.TargetPath = Join-Path $env:ProgramFiles 'AutoHotkey\v2\AutoHotkey64_UIA.exe'
    $link.Arguments = '"' + (Join-Path $env:ProgramFiles 'virtual-desktops\virtual-desktops.ahk') + '"'
    $link.Save()
  }
  $spec = Get-Content -LiteralPath "$env:LOCALAPPDATA\WSL-Recovery\Arch-online-storage\store.json" -Raw | ConvertFrom-Json
  Start-EnrolledWorker $spec.identity
  & "$PSScriptRoot\verify-restored-arch.ps1"
  Write-Host 'Verified restored Arch and Windows storage task. Reboot and verify sign-in integration on the isolated machine.'
}

$log = Join-Path $env:TEMP ('arch-migration-' + [guid]::NewGuid() + '.log')
Start-Transcript -Path $log | Out-Null
try { Invoke-Migration } finally { Stop-Transcript | Out-Null; Write-Host "Migration log: $log" }
