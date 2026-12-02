function Get-VerifiedVersion([string]$Target, [string]$Machine, [string[]]$VolumeIds) {
  if ($Machine -notmatch '^[a-zA-Z0-9][a-zA-Z0-9-]{0,62}$') { throw 'Invalid source computer name' }
  $versions = wbadmin.exe get versions "-backupTarget:$Target" "-machine:$Machine" | Out-String
  if ($LASTEXITCODE -ne 0) { throw 'Cannot read the backup catalog' }
  $pattern = '(?m)^.*?:[ \t]*(\d{1,4}[./-]\d{1,2}[./-]\d{1,4}-\d{1,2}:\d{2})[ \t]*\r?$'
  $ids = @([regex]::Matches($versions, $pattern) | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique)
  if ($ids.Count -ne 1) { throw 'Expected exactly one catalog version on fresh media; no restore launcher published' }
  $items = wbadmin.exe get items "-version:$($ids[0])" "-backupTarget:$Target" "-machine:$Machine" | Out-String
  if ($LASTEXITCODE -ne 0) { throw 'Cannot read items for the selected version' }
  foreach ($id in $VolumeIds) {
    if ($items -notmatch [regex]::Escape($id)) { throw "Missing source volume $id in the backup catalog" }
  }
  $ids[0]
}

function Get-VolumeGuid($Volume) {
  if ($Volume.Path -notmatch '^\\\\\?\\Volume\{([0-9a-f-]{36})\}\\$') { throw 'Cannot identify the Windows volume' }
  ([guid]$Matches[1]).ToString()
}

function Get-CopyBudget([string[]]$Paths) {
  $pending = [Collections.Generic.Stack[string]]::new()
  foreach ($path in $Paths) { $pending.Push($path) }
  [long]$bytes = 0
  while ($pending.Count) {
    $item = Get-Item -Force -LiteralPath $pending.Pop()
    if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
    if ($item.PSIsContainer) {
      $bytes += 4096
      foreach ($child in (Get-ChildItem -Force -LiteralPath $item.FullName)) { $pending.Push($child.FullName) }
    } else { $bytes += 4096 * [math]::Ceiling($item.Length / 4096) }
  }
  $bytes
}

function Get-CopyPlan([string]$C, [string]$D, [string]$Profile) {
  $oldHome = Join-Path $C "Users\$Profile"
  $oldLocal = Join-Path $oldHome 'AppData\Local'
  @(
    @{From=(Join-Path $D 'WSL'); To='D:\WSL'; Private=$true},
    @{From=(Join-Path $oldLocal 'WSL-Recovery'); To=(Join-Path $env:LOCALAPPDATA 'WSL-Recovery'); Private=$true},
    @{From=(Join-Path $C 'Program Files\Python310'); To=(Join-Path $env:ProgramFiles 'Python310')},
    @{From=(Join-Path $oldHome '.wslconfig'); To=(Join-Path $env:USERPROFILE '.wslconfig'); File=$true},
    @{From=(Join-Path $C 'Program Files\AutoHotkey'); To=(Join-Path $env:ProgramFiles 'AutoHotkey'); Optional='AutoHotkey'},
    @{From=(Join-Path $C 'Program Files\virtual-desktops'); To=(Join-Path $env:ProgramFiles 'virtual-desktops'); Optional='virtual-desktops'},
    @{From=(Join-Path $oldHome 'update-control'); To=(Join-Path $env:USERPROFILE 'update-control'); Optional='update-control'}
  )
  foreach ($file in 'disable-updates.cmd','restore-updates.cmd','toggle-reduced-motion.bat') {
    @{From=(Join-Path $oldHome "Desktop\$file"); To=(Join-Path ([Environment]::GetFolderPath('DesktopDirectory')) $file); File=$true; Optional=$file}
  }
  foreach ($path in '.claude\chrome\chrome-native-host.bat','AppData\Local\Packages\Microsoft.WindowsTerminal_8wekyb3d8bbwe\LocalState\settings.json') {
    @{From=(Join-Path $oldHome $path); To=(Join-Path $env:USERPROFILE $path); File=$true; Optional=$path}
  }
}

function Publish-RecoveryKit([string]$Target, [string]$Image, [string]$Stage, [string]$Published, $Receipt) {
  $Receipt.version = Get-VerifiedVersion $Target $Receipt.machine $Receipt.volumeIds
  $folders = @(Get-ChildItem -LiteralPath (Join-Path $Image $Receipt.machine) -Directory | Where-Object Name -match '^Backup \d{4}-\d\d-\d\d \d{6}$')
  if ($folders.Count -ne 1) { throw 'Expected one fresh image folder' }
  $images = @(Get-ChildItem -LiteralPath $folders[0].FullName -File | Where-Object Extension -in '.vhd','.vhdx')
  if ($images.Count -lt 3 -or @($images | Where-Object Length -le 0).Count) { throw 'Missing or empty volume images on backup media' }
  $Receipt.images = @($images | Select-Object Name,Length)
  $Receipt.folder = $folders[0].Name
  $Receipt.capturedUtc = [DateTime]::UtcNow.ToString('o')
  $Receipt | ConvertTo-Json -Depth 4 | Set-Content -Encoding UTF8 "$Stage\image-set.json"
  $command = [IO.File]::ReadAllText("$Stage\Restore-Full-PC.cmd.in").Replace('@MACHINE@',$Receipt.machine).Replace('@VERSION@',$Receipt.version).Replace('@KIT@',$Receipt.kitId)
  $command = $command.Replace('@VOL1@',$Receipt.volumeIds[0]).Replace('@VOL2@',$Receipt.volumeIds[1]).Replace('@EFI@',$Receipt.volumeIds[2])
  [IO.File]::WriteAllText("$Stage\Restore-Full-PC.cmd", ($command -replace '\r?\n', "`r`n"), [Text.Encoding]::ASCII)
  Remove-Item -LiteralPath "$Stage\Restore-Full-PC.cmd.in"
  Set-Content -LiteralPath (Join-Path (Split-Path -Parent $Published) 'arch-recovery-media.id') -Value $Receipt.kitId -Encoding ASCII
  Move-Item -LiteralPath $Stage -Destination $Published
  Write-Host "Catalog verified: $($Receipt.version). Recovery launchers published in $Published. An isolated restore drill is still required."
}
