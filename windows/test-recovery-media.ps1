$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\recovery-catalog.ps1"
function Assert($Value, [string]$Message) { if (!$Value) { throw $Message } }
function Refuse([scriptblock]$Action, [string]$Pattern) {
  try { & $Action } catch { if ($_.Exception.Message -like $Pattern) { return }; throw }
  throw "Expected refusal: $Pattern"
}
$parseErrors = $null
$tokens = $null
$ast = [Management.Automation.Language.Parser]::ParseFile("$PSScriptRoot\restore-arch-migration.ps1",[ref]$tokens,[ref]$parseErrors)
Assert ($parseErrors.Count -eq 0) ($parseErrors -join "`n")
foreach ($fn in $ast.EndBlock.Statements | Where-Object { $_ -is [Management.Automation.Language.FunctionDefinitionAst] }) { . ([scriptblock]::Create($fn.Extent.Text)) }

$ids = @(1..3 | ForEach-Object { [guid]::NewGuid().ToString() })
$media = [guid]::NewGuid().ToString()
Assert ((Get-VolumeGuid @{Path="\\?\Volume{$media}\"}) -eq $media) 'Volume GUID parse'
$version = '12/02/2026-20:01'
$versions = "Backup time: 12/02/2026 20:01`r`nLocalized version field: $version`r`n"
$items = $ids -join "`n"
function wbadmin.exe {
  Assert ($args[0] -eq 'get' -and '-backupTarget:F:' -in $args -and '-machine:TEST-PC' -in $args) 'Unexpected catalog command'
  $global:LASTEXITCODE = 0
  if ($args[1] -eq 'versions') { return $versions }
  Assert ($args[1] -eq 'items' -and "-version:$version" -in $args) 'Unexpected version'
  $items
}
Assert ((Get-VerifiedVersion 'F:' TEST-PC $ids) -ceq $version) 'Failed to pin catalog'
$versions += 'Version: 12/01/2026-20:01'
Refuse { Get-VerifiedVersion 'F:' TEST-PC $ids } '*one catalog version*'
$versions = "Another local label: $version"
$items = $ids[0..1] -join "`n"
Refuse { Get-VerifiedVersion 'F:' TEST-PC $ids } '*Missing source volume*'
Refuse { Get-VerifiedVersion 'F:' 'test&pc' $ids } '*computer name*'

$set = [pscustomobject]@{schema=1; machine='TEST-PC'; profile='old user'; folder='Backup 2026-12-02 200101'; kitId=$media; sourceMachineId=$ids[0]; volumeIds=$ids;
  cMigrationBytes=100; dUsed=100; images=@(1..3 | ForEach-Object { [pscustomobject]@{Name="$_.vhdx";Length=10} })}
Assert-Receipt $set
$set.images[0].Name = '..\other.vhdx'; Refuse { Assert-Receipt $set } '*Invalid or duplicate*'; $set.images[0].Name = '1.vhdx'
$set.images[1].Name = '1.vhdx'; Refuse { Assert-Receipt $set } '*Invalid or duplicate*'; $set.images[1].Name = '2.vhdx'
$plan = @(Get-CopyPlan 'C:\' 'D:\' $set.profile)
Assert ('D:\WSL' -in $plan.To -and (Join-Path $env:LOCALAPPDATA 'WSL-Recovery') -in $plan.To -and (Join-Path $env:USERPROFILE '.wslconfig') -in $plan.To) 'Missing boot components'
Assert (@($plan | Where-Object { $_.To -like '*Python310' -or $_.To -like '*AutoHotkey' -or $_.To -like '*virtual-desktops' }).Count -eq 3) 'Missing Windows dependencies'

$tmp = Join-Path $env:TEMP ([guid]::NewGuid().ToString())
[IO.Directory]::CreateDirectory($tmp) | Out-Null
try {
  $imagesDir = Join-Path $tmp 'WindowsImageBackup'; $imageFolder = Join-Path $imagesDir 'TEST-PC\Backup 2026-12-02 200101'
  $stage = Join-Path $tmp 'arch-recovery.incomplete'; $published = Join-Path $tmp 'arch-recovery'
  [IO.Directory]::CreateDirectory($imageFolder) | Out-Null; [IO.Directory]::CreateDirectory($stage) | Out-Null
  foreach ($i in 1..3) { Set-Content -Encoding ASCII -LiteralPath "$imageFolder\$i.vhdx" 'fixture only' }
  Copy-Item -LiteralPath "$PSScriptRoot\Restore-Full-PC.cmd.in" -Destination $stage
  $receipt = [ordered]@{machine='TEST-PC';volumeIds=$ids;kitId=$media}
  Refuse { Publish-RecoveryKit 'F:' $imagesDir $stage $published $receipt } '*Missing source volume*'
  Assert (!(Test-Path -LiteralPath $published)) 'Published incomplete kit'
  $items = $ids -join "`n"
  Publish-RecoveryKit 'F:' $imagesDir $stage $published $receipt
  $rendered = [IO.File]::ReadAllText("$published\Restore-Full-PC.cmd")
  Assert ($rendered -notmatch '@(VERSION|MACHINE|VOL1|VOL2|EFI|KIT)@' -and $rendered.Contains("-version:$version") -and $rendered.Contains($media)) 'Wrong rendered WinRE command'
  Assert ((Get-Content -LiteralPath "$tmp\arch-recovery-media.id") -ceq $media) 'Kit marker missing'
  $stored = Get-Content -LiteralPath "$published\image-set.json" -Raw | ConvertFrom-Json
  Assert ($stored.version -eq $version -and $stored.images.Count -eq 3 -and $stored.folder -eq 'Backup 2026-12-02 200101') 'Wrong migration receipt'
  $source = Join-Path $tmp 'original'; $dest = Join-Path $tmp 'copy'
  [IO.Directory]::CreateDirectory($source) | Out-Null
  Set-Content -Encoding ASCII -LiteralPath "$source\witness" -Value 'known content'
  Assert ((Get-CopyBudget @($source)) -eq 8192) 'Incorrect migration budget'
  $OwnerSid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
  function robocopy.exe {
    Assert ('/B' -in $args -and '/SPARSE:Y' -in $args -and '/MIR' -notin $args) 'Unsafe copy flags'
    Copy-Item -LiteralPath (Join-Path $args[0] 'witness') -Destination $args[1]
    $global:LASTEXITCODE = 1
  }
  Copy-ImageTree @{ From=$source; To=$dest; Private=$true }
  Assert ((Get-FileHash "$dest\witness").Hash -eq (Get-FileHash "$source\witness").Hash) 'Wrong copied file'
  Assert ((Get-Acl -LiteralPath $dest).AreAccessRulesProtected) 'Private destination inherited its ACL'
  Refuse { Copy-ImageTree @{ From=$source; To=$dest } } '*existing destination*'
  $local = $env:LOCALAPPDATA
  try {
    $env:LOCALAPPDATA = $tmp; $dir = Join-Path $tmp 'WSL-Recovery\Arch-online-storage'
    [IO.Directory]::CreateDirectory($dir) | Out-Null
    Set-Content -LiteralPath "$dir\worker.log" 'copied log'
    function Start-ScheduledTask { Set-Content -LiteralPath "$dir\worker.log" 'stamp INFO Storage worker ready for fixture' }
    function Get-ScheduledTask { [pscustomobject]@{State='Running'} }
    Start-EnrolledWorker 'fixture'
    Assert (@(Get-ChildItem -LiteralPath $dir -Filter 'worker.pre-restore-*.log').Count -eq 1) 'Reused stale worker log'
  } finally { $env:LOCALAPPDATA = $local }
} finally { Remove-Item -LiteralPath $tmp -Recurse -Force }
$trace = [Collections.Generic.List[string]]::new()
function Get-Item($LiteralPath) { [pscustomobject]@{ FullName=$LiteralPath; Length=10 } }
function Get-DiskImage($ImagePath) { [pscustomobject]@{Attached=($ImagePath -like "*$busy")} }
function Mount-DiskImage($ImagePath,$Access,[switch]$PassThru) {
  Assert ($Access -ceq 'ReadOnly' -and $PassThru) 'Writable image mount'
  $trace.Add("mount:$(Split-Path -Leaf $ImagePath)"); [pscustomobject]@{ Number=1 }
}
function Get-Disk { [pscustomobject]@{ IsReadOnly=$readOnly } }
function Get-Volume { [pscustomobject]@{DriveLetter='P'} }
function Dismount-DiskImage($ImagePath) { $trace.Add("release:$(Split-Path -Leaf $ImagePath)") }
function Find-ImageRoot($Roots,$Witness,$Expected) { if ($Witness -like '*store.json') { 'C:\' } else { 'D:\' } }
function Assert-NewPath($Path) { $trace.Add('preflight'); if ($Path -eq $collision) { throw 'Occupied destination' } }
function Copy-ImageTree($Entry) { $trace.Add('copy'); if ($copyFail) { throw 'Copy failed' } }
$busy = '2.vhdx'; $readOnly = $true
Refuse { Restore-ImageSet $set $env:TEMP @{} } '*already mounted*'
Assert (($trace -join ',') -eq 'mount:1.vhdx,release:1.vhdx') 'Touched a pre-existing mount'
$trace.Clear(); $busy = '-none'; $readOnly = $false
Refuse { Restore-ImageSet $set $env:TEMP @{} } '*not read-only*'
Assert (($trace -join ',') -eq 'mount:1.vhdx,release:1.vhdx') 'Writable source not immediately released'
$trace.Clear(); $readOnly = $true; $collision = (Join-Path $env:USERPROFILE '.wslconfig')
Refuse { Restore-ImageSet $set $env:TEMP @{} } '*Occupied destination*'
Assert ('copy' -notin $trace -and $trace[-1] -eq 'release:3.vhdx') 'Partial write on collision'
$trace.Clear(); $collision = ''; $copyFail = $true
Refuse { Restore-ImageSet $set $env:TEMP @{} } '*Copy failed*'
Assert ($trace[-1] -eq 'release:3.vhdx') 'Leaked an image mount after copy failed'
$trace.Clear(); $copyFail = $false; Restore-ImageSet $set $env:TEMP @{}
Assert (($trace | Where-Object { $_ -eq 'copy' }).Count -eq @($plan | Where-Object { !$_.Optional }).Count -and $trace[-1] -eq 'release:3.vhdx') 'Incomplete copy plan'
$template = Get-Content -LiteralPath "$PSScriptRoot\Restore-Full-PC.cmd.in" -Raw
Assert ($template -match 'Control\\MiniNT' -and $template -match 'choice.exe' -and $template -match 'start sysrecovery .*?-restoreAllVolumes' -and $template -notmatch '-quiet|-recreateDisks') 'Unsafe full restore invocation'
Write-Host 'PASS catalog pinning, EFI/data membership, copy plan, occupied destination, read-only mount ownership, cleanup and WinRE safeguards'
