$ErrorActionPreference = 'Stop'

function Assert($condition, [string]$message) {
  if (-not $condition) { throw $message }
}

function Parse([string]$name) {
  $tokens = $null
  $errors = $null
  $ast = [System.Management.Automation.Language.Parser]::ParseFile(
    (Join-Path $PSScriptRoot $name), [ref]$tokens, [ref]$errors)
  Assert ($errors.Count -eq 0) ($errors -join "`n")
  $ast
}

$ast = Parse 'check-wsl-disk.ps1'
$null = Parse 'fix-wsl-disk.ps1'
$calls = $ast.FindAll({
  param($node)
  $node -is [System.Management.Automation.Language.CommandAst] -and
    $node.GetCommandName() -match '^wsl(\.exe)?$'
}, $true)
Assert ($calls.Count -eq 1 -and $calls[0].Extent.Text -eq 'wsl.exe -l --running -q 2>$null') 'Only the WSL status query may run'

$admin = $ast.Find({
  param($node)
  $node -is [System.Management.Automation.Language.AssignmentStatementAst] -and
    $node.Left.VariablePath.UserPath -eq 'isAdmin'
}, $true)
$toast = $ast.Find({
  param($node)
  $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Toast'
}, $true)
Assert ($admin -and $toast) 'The mock boundaries were not found'
$successExit = $ast.EndBlock.Statements[-1]
Assert ($successExit.Extent.Text -eq 'exit $resultCode') 'The normal script exit moved'
$source = $ast.Extent.Text.Substring(0, $successExit.Extent.StartOffset)
$source = $source.Replace($admin.Extent.Text, '$isAdmin = $true').Replace(
  $toast.Extent.Text, 'function Toast([string]$title, [string]$body) { if ($Notify) { $script:trace.Add("toast:$body") } }')
$move = $ast.Find({
  param($n)
  $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Invoke-OfflinePass'
}, $true)
$source = $source.Replace($move.Extent.Text, 'function Invoke-OfflinePass { $script:trace.Add("move"); 1 }')
$checker = [scriptblock]::Create($source)
function Get-Volume { [pscustomobject]@{FileSystem='NTFS'; AllocationUnitSize=4096} }

function wsl.exe {
  Assert (($args -join ' ') -eq '-l --running -q') 'Unexpected WSL command'
  $script:trace.Add('list')
  $global:LASTEXITCODE = $script:statusCode
  $script:statusText
}

function fsutil {
  Assert ($args.Count -eq 3 -and $args[0] -eq 'file' -and
    $args[2] -eq 'D:\isolated-test\ext4.vhdx') 'Unexpected fsutil command'
  $global:LASTEXITCODE = 0
  $script:trace.Add($args[1])
  switch ($args[1]) {
    'queryOptimizeMetadata' {
      $script:measurements.Dequeue()
      'File metadata used: 4000000 (0x3d0900)'
      'File metadata allocated: 5000000 (0x4c4b40)'
      'Records: 10'; 'Resident: 2'; 'Nonresident: 2'; 'Total: 4'
      "Active: $script:busy"; 'Pending: 0'
    }
    'optimizeMetadata' { $global:LASTEXITCODE = $script:packExit; 'mock compaction' }
    default { throw "Unexpected fsutil operation: $($args[1])" }
  }
}

function Start-Process { throw 'Unexpected process launch' }
function Start-Sleep { throw 'Unexpected wait' }
function Get-PSDrive { [pscustomobject]@{ Free = 40GB } }
function Get-ScheduledTask { [pscustomobject]@{ Description = $script:taskDescription } }
function New-ScheduledTaskAction { $script:taskAction = $args; 'mock action' }
function New-ScheduledTaskTrigger { 'mock trigger' }
function New-ScheduledTaskSettingsSet { 'mock settings' }
function New-ScheduledTaskPrincipal { 'mock principal' }
function Register-ScheduledTask {
  $script:trace.Add('register')
  $script:taskDescription = $args[[array]::IndexOf($args, '-Description') + 1]
}

function Check([string]$name, [string]$status, [int]$statusCode, [string]$after,
               [string]$expectedMode, [bool]$critical, [switch]$DryRun) {
  $script:busy = [int]($name -eq "busy volume")
  $script:packExit = if ($name -eq "optimizer failure") { 1 } else { 0 }
  $script:statusText = $status
  $script:statusCode = $statusCode
  $script:trace = [System.Collections.Generic.List[string]]::new()
  $script:measurements = [System.Collections.Queue]::new()
  $script:measurements.Enqueue('Attribute list: 239520 (0x3a7a0)')
  if (-not $DryRun) { $script:measurements.Enqueue($after) }
  if ($name -eq 'early offline') { $script:measurements.Enqueue('Attribute list: 179968 (0x2bf00)') }
  $script:taskDescription = if ($name -eq 'running') { 'previous task [v1]' } else { 'current task [v4]' }
  $output = (& $checker -Path 'D:\isolated-test\ext4.vhdx' -Log '' -Notify -DryRun:$DryRun) -join "`n"
  Assert ($output.Contains($expectedMode)) "$name mode"
  Assert ($output.Contains('CRITICAL:') -eq $critical) "$name critical log"
  Assert ([bool]($script:trace -like 'toast:NTFS metadata at *') -eq $critical) "$name critical toast"
  $operations = @($script:trace -notlike 'toast:*') -join ','
  $expected = if ($DryRun) { 'queryOptimizeMetadata,list' } else { 'queryOptimizeMetadata,list,optimizeMetadata,queryOptimizeMetadata' }
  if ($name -eq 'busy volume') { $expected = 'queryOptimizeMetadata,list,queryOptimizeMetadata' }
  if ($name -eq 'early offline') { $expected += ',move,optimizeMetadata,queryOptimizeMetadata' }
  if ($name -eq 'optimizer failure') { Assert ($output.Contains('ERROR: optimizer failed')) 'failures must be reported' }
  if ($name -eq 'running') {
    $expected += ',register'
    Assert ($script:taskDescription.EndsWith('[v4]') -and
      $script:taskDescription.Contains('while WSL is already stopped')) 'Task description and version'
    Assert (($script:taskAction -join ' ') -match ' -Notify$') 'Scheduled task notifications'
  }
  Assert ($operations -eq $expected) "$name operations were $operations"
  Assert ($script:measurements.Count -eq 0) "$name metadata reads"
  if ($name -eq 'unknown metadata') {
    Assert ($output.Contains('could not verify NTFS metadata')) 'Unreadable result warning'
    Assert (-not ($script:trace -like 'toast:Compacted*')) 'Unreadable result cannot show a compaction success'
  }
  "PASS $name"
}

Check 'running' "archlinux`0" 0 'Attribute list: 239488 (0x3a780)' 'online, WSL running' $true
Check 'stopped' "`r`n`0" 0 'Attribute list: 239424 (0x3a740)' 'offline, WSL already stopped' $true
Check 'uncertain status' '' 1 'Attribute list: 179968 (0x2bf00)' 'online, WSL status unavailable' $false
Check 'unknown metadata' 'archlinux' 0 'unknown metadata' 'online, WSL running' $false
Check 'dry run' 'archlinux' 0 '' '[dry-run] would run: fsutil file optimizeMetadata' $true -DryRun

Check 'early offline' '' 0 'Attribute list: 190016 (0x2e640)' 'offline, WSL already stopped' $false
Check 'early online' 'archlinux' 0 'Attribute list: 190016 (0x2e640)' 'online, WSL running' $false
Check 'optimizer failure' '' 0 'Attribute list: 190016 (0x2e640)' 'offline, WSL already stopped' $false

Check 'busy volume' '' 0 'Attribute list: 190016 (0x2e640)' 'Deferred: Windows already reports' $false
