$ErrorActionPreference = 'Stop'
$root = Join-Path $env:TEMP ('arch-sparse-test-' + [guid]::NewGuid())
$source = Join-Path $root 'source'
$dest = Join-Path $root 'destination'
$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class SparseRecoverySize {
    [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
    public static extern uint GetCompressedFileSizeW(string file, out uint high);
}
'@
try {
  [IO.Directory]::CreateDirectory($source) | Out-Null
  $file = Join-Path $source 'member.bin'
  [IO.File]::WriteAllBytes($file,[byte[]](23))
  & fsutil.exe sparse setflag $file | Out-Host
  if ($LASTEXITCODE -ne 0) { throw 'Cannot create disposable sparse fixture' }
  $stream = [IO.File]::OpenWrite($file)
  try { $stream.Position = 32MB; $stream.WriteByte(42); $stream.Flush($true) } finally { $stream.Dispose() }
  $options = @('/E','/SPARSE:Y','/COPY:DAT','/DCOPY:DAT','/XJ','/R:0','/W:0','/NJH','/NJS','/NFL','/NDL','/NP')
  if ($admin) { $options += '/B' }
  & robocopy.exe $source $dest @options | Out-Host
  if ($LASTEXITCODE -ge 8) { throw "Sparse copy failed: $LASTEXITCODE" }
  $copy = Get-Item -LiteralPath (Join-Path $dest 'member.bin')
  $stream = [IO.File]::Open($copy.FullName,'Open','ReadWrite','Read')
  try { $stream.Flush($true) } finally { $stream.Dispose() }
  [uint32]$high = 0
  $allocated = [SparseRecoverySize]::GetCompressedFileSizeW($copy.FullName,[ref]$high)
  if ($copy.Length -ne (32MB + 1) -or !($copy.Attributes -band [IO.FileAttributes]::SparseFile) -or $high -ne 0 -or $allocated -eq 0 -or $allocated -ge 1MB -or
      (Get-FileHash -LiteralPath $copy.FullName).Hash -ne (Get-FileHash -LiteralPath $file).Hash) { throw 'Sparse allocation or content did not survive' }
  Write-Host "PASS native NTFS sparse copy: $($copy.Length) logical bytes, $allocated allocated; backup privilege mode=$admin"
} finally { if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force } }
