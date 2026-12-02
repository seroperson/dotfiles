$ErrorActionPreference = 'Stop'
$tokens = $null
$errors = $null
$path = Join-Path $PSScriptRoot 'restore-wsl.cmd'
$source = [IO.File]::ReadAllText($path)
$ast = [System.Management.Automation.Language.Parser]::ParseInput($source, [ref]$tokens, [ref]$errors)
if ($errors.Count) { throw ($errors -join "`n") }
# Load only function definitions. All native calls below are recorded, not run
foreach ($fn in $ast.EndBlock.Statements | Where-Object { $_ -is [System.Management.Automation.Language.FunctionDefinitionAst] }) {
  . ([scriptblock]::Create($fn.Extent.Text))
}
$Distro = 'archlinux-home-recovery'
$User = 'fixture'
$ScriptFile = 'fixture'
function Test-Path { $true }
function Get-ChildItem { if ($script:occupied) { [pscustomobject]@{PSChildName='{12345678-0000-0000-0000-000000000000}'} } }
function Read-Password { 'fixture' }
function Read-Host { '' }
function wsl.exe {
  $global:LASTEXITCODE = 0
  if ($args -contains 'wslpath') { $global:LASTEXITCODE = $script:pathCode; return '/fixture' }
  if ($args[0] -eq '--terminate' -and $args[1] -eq $Distro) { $script:trace.Add('terminate'); return }
  if ($args -notcontains 'bash' -or $args -notcontains $Distro) { throw "Unexpected WSL invocation: $args" }
  $stage = $args[-1]
  $script:trace.Add($stage)
  'progress with a failing exit is not success'
  if ($stage -eq $script:failStage) {
    $global:LASTEXITCODE = $script:stageCode
    $script:failStage = ''
  }
}
function Check([string]$stage, [int]$code, [int]$pathCode, [bool]$failure, [string]$expected) {
  $script:pathCode = $pathCode
  $script:stageCode = $code
  $script:failStage = $stage
  $script:trace = [System.Collections.Generic.List[string]]::new()
  $failed = $false
  try { Invoke-RecoveryStages } catch { $failed = $true }
  if ($failed -ne $failure -or ($script:trace -join ',') -ne $expected) {
    throw "stage=$stage code=$code path=$pathCode failed=$failed trace=$script:trace"
  }
}
$script:occupied = $false
Assert-FreshTarget
$script:occupied = $true
$refused = $false
try { Assert-FreshTarget } catch { $refused = $true }
if (-not $refused) { throw 'Accepted an existing registration' }
Check '' 0 1 $true ''
Check 'system' 1 0 $true 'system'
Check 'checkpw' 10 0 $true 'system,unpack,checkpw'
Check 'restore' 1 0 $true 'system,unpack,checkpw,restore'
Check 'checkpw' 12 0 $false 'system,unpack,checkpw,checkpw,restore,terminate,home'
'PASS empty-host gate, native output plus failure, wslpath failure and password retry isolation'
