param([string]$Path)
Add-Type -Namespace W -Name K -MemberDefinition '[DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)] public static extern uint GetCompressedFileSizeW(string p, out uint hi);'
$hi = 0; $lo = [W.K]::GetCompressedFileSizeW($Path, [ref]$hi)
'{0} allocated MiB' -f ((([uint64]$hi -shl 32) + $lo) / 1MB)
