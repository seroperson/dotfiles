#!/usr/bin/bash
set -u

# Only the mounted root and its NBD backend establish guest ownership
classify_guest_root() {
  local mount=$1 tree=$2 owner dev marker
  if [[ $mount =~ ^/dev/(nbd[0-9]+)\ ext4$ ]]; then
    dev=${BASH_REMATCH[1]}
    owner=$(cat "$tree/etc/arch-online-storage-id") &&
      [[ $owner =~ ^arch-store-[0-9a-f]{32}$ && $(cat "$tree/sys/class/block/$dev/backend") == "$owner" ]] || return 1
    echo enrolled
  elif [[ $mount =~ ^/dev/sd[a-z]+\ ext4$ ]]; then
    for marker in /etc/arch-online-storage-id /run/arch-storage /etc/systemd/system/arch-online-{reconnect.service,reclaim.service,reclaim.timer}; do
      [[ ! -e $tree$marker && ! -L $tree$marker ]] || return 1
    done
    echo conventional
  else
    return 1
  fi
}

guest_disk_layout() {
  local mount
  mount=$(/usr/bin/findmnt -nro SOURCE,FSTYPE -M /) && classify_guest_root "$mount" ''
}

conventional_host() (
  local script=${1:-$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/wsl-disk-layout.ps1} winScript result
  case $(/usr/bin/findmnt -no SOURCE,FSTYPE -M /mnt/d) in
    'D:\ 9p'|'D:\ drvfs') ;;
    *) return 1 ;;
  esac
  winScript=$(/usr/bin/wslpath -w "$script") || return 1
  cd / || return 1
  result=$(/usr/bin/timeout --kill-after=2s 15s /mnt/c/Windows/System32/WindowsPowerShell/v1.0/powershell.exe \
    -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "$winScript" -FromGuest) && [[ ${result%$'\r'} == conventional ]]
)

windows_pressure() (
  cd / || exit 1
  local query
  query=$(/usr/bin/cat <<'POWERSHELL'
$ErrorActionPreference = 'Stop'
$location = (Get-Location).ProviderPath
if ($location -notmatch '^\\\\wsl(?:\.localhost|\$)\\([^\\]+)\\?$') {
    throw 'Cannot identify the running WSL distribution'
}
$distro = $Matches[1]
$registered = @(Get-ChildItem -LiteralPath 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Lxss' |
    Get-ItemProperty | Where-Object { $_.DistributionName -eq $distro })
if ($registered.Count -ne 1 -or $registered[0].Version -ne 2) {
    throw 'Cannot resolve the active WSL 2 registration'
}
$entry = $registered[0]
if (-not [IO.Path]::IsPathRooted($entry.BasePath) -or
    $entry.VhdFileName -notmatch '^[^\\/:]+\.vhdx$') {
    throw 'The active WSL registration does not identify a VHDX'
}
$vhd = Join-Path -Path $entry.BasePath -ChildPath $entry.VhdFileName
$fsutil = Join-Path -Path ([Environment]::SystemDirectory) -ChildPath 'fsutil.exe'
$output = & $fsutil file queryOptimizeMetadata $vhd 2>&1
if ($LASTEXITCODE -ne 0) { throw 'NTFS metadata query failed' }
$values = @(
    foreach ($line in $output) {
        if ($line -match ':\s*([0-9]+)\s*\(0x([0-9a-fA-F]+)\)\s*$') {
            $decimal = [uint64]$Matches[1]
            if ($decimal -ne [Convert]::ToUInt64($Matches[2], 16)) {
                throw 'NTFS metadata fields disagree'
            }
            $decimal
        }
    }
)
# The first of the three decimal / hexadecimal pairs is the attribute-list size
if ($values.Count -ne 3 -or $values[1] -gt $values[2]) {
    throw 'Unexpected NTFS metadata output'
}
$os = Get-CimInstance -ClassName Win32_OperatingSystem
$total = $os.TotalVirtualMemorySize
$free = $os.FreeVirtualMemory
if ($null -eq $total -or $null -eq $free -or $total -le 0 -or $free -gt $total) {
    throw 'Cannot read Windows commit'
}
$commit = [math]::Round(100 * ($total - $free) / $total)
[Console]::WriteLine(('{0} {1}' -f $values[0], $commit))
POWERSHELL
  ) || exit 1
  /usr/bin/timeout --kill-after=2s 12s \
    /mnt/c/Windows/System32/WindowsPowerShell/v1.0/powershell.exe \
    -NoLogo -NoProfile -NonInteractive -Command "$query"
)

pack_metadata() {
  conventional_host || return 1
  local script
  script=$(/usr/bin/cat <<'POWERSHELL'
$ErrorActionPreference = 'Stop'
$name = 'WSL disk health check'
$task = Get-ScheduledTask -TaskPath '\' -TaskName $name
if ($task.Description -notmatch '\[v5\]$' -or @($task.Actions).Count -ne 1 -or
    $task.Actions.Execute -ine "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -or
    $task.Actions.Arguments -ine '-WindowStyle Hidden -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "D:\WSL\check-wsl-disk.ps1" -Notify') {
    throw 'Expected the installed online-safe WSL disk health task'
}
$started = (Get-ScheduledTaskInfo -TaskPath '\' -TaskName $name).LastRunTime
$running = $task.State -eq 'Running'
$watch = [IO.FileSystemWatcher]::new('D:\WSL', 'check-wsl-disk.log')
try {
    if (-not $running) { Start-ScheduledTask -TaskPath '\' -TaskName $name }
    $deadline = (Get-Date).AddSeconds(45)
    do {
        $null = $watch.WaitForChanged([IO.WatcherChangeTypes]::Changed, 1000)
        $info = Get-ScheduledTaskInfo -TaskPath '\' -TaskName $name
        if (($running -or $info.LastRunTime -gt $started) -and (Get-ScheduledTask -TaskPath '\' -TaskName $name).State -eq 'Ready') {
            exit $info.LastTaskResult
        }
    } while ((Get-Date) -lt $deadline)
    throw 'Timed out waiting for the disk health task'
} finally { $watch.Dispose() }
POWERSHELL
  ) || return 1
  /usr/bin/timeout --kill-after=2s 55s \
    /mnt/c/Windows/System32/WindowsPowerShell/v1.0/powershell.exe \
    -NoLogo -NoProfile -NonInteractive -Command "$script"
}

guard() {
  local result attr commit
  if ! result=$(windows_pressure 2>/dev/null); then
    printf 'wsl-trim-guard: skip, Windows VHDX metadata or commit query unavailable\n' >&2
    return 1
  fi
  result=${result%$'\r'}
  if ! [[ $result =~ ^(0|[1-9][0-9]{0,5})\ (0|[1-9][0-9]{0,2})$ ]]; then
    printf 'wsl-trim-guard: skip, unreadable Windows VHDX metadata or commit\n' >&2
    return 1
  fi
  attr=${BASH_REMATCH[1]}
  commit=${BASH_REMATCH[2]}
  if (( attr > 262144 || commit > 100 )); then
    printf 'wsl-trim-guard: skip, Windows measurement out of range\n' >&2
    return 1
  fi
  if (( attr >= 212000 )); then
    if [[ ${1-} == manual ]] && (( commit <= 85 )); then
      printf 'Requesting Windows metadata packing at %s bytes\n' "$attr" >&2
      pack_metadata || printf 'Windows task did not complete packing; rechecking pressure\n' >&2
      guard
      return $?
    fi
    printf 'wsl-trim-guard: skip, VHDX metadata %s bytes (stop at 212000), Windows commit %s%%\n' "$attr" "$commit" >&2
    return 1
  fi
  if (( commit > 85 )); then
    printf 'wsl-trim-guard: skip, Windows commit %s%% (stop above 85%%)\n' "$commit" >&2
    return 1
  fi
  printf 'wsl-trim-guard: VHDX metadata %s bytes, Windows commit %s%%\n' "$attr" "$commit"
}

discard() {
  /usr/bin/fstrim "$@"
}

trim_lock() {
  /usr/bin/flock --nonblock 9
}

guarded_trim() {
  local mode=$1
  shift
  if ! trim_lock; then
    printf 'wsl-trim-guard: skip, automatic trim lock unavailable\n' >&2
    return 1
  fi
  guard "$mode" || return 1
  discard "$@" || return 2
}

root_size() {
  local device
  device=$(/usr/bin/findmnt -nro SOURCE /) || return 1
  /usr/bin/blockdev --getsize64 "$device"
}

sweep() {
  local minimum=$1 chunk_gib=$2 cursor=${3-} bytes offset=0 result mode=scheduled
  local chunk_bytes=$((chunk_gib*1024*1024*1024))
  bytes=$(root_size) || return 2
  [[ $bytes =~ ^[1-9][0-9]*$ ]] || return 2
  if [[ -n $cursor ]]; then
    mode=manual
    trim_lock || { printf 'wsl-trim-guard: trim lock unavailable\n' >&2; return 1; }
    if [[ -s $cursor ]]; then
      read -r offset < "$cursor" || offset=0
      if ! [[ $offset =~ ^(0|[1-9][0-9]{0,17})$ ]] || (( offset >= bytes || offset % chunk_bytes )); then
        offset=0
      fi
    fi
  fi
  while (( offset < bytes )); do
    guarded_trim "$mode" --minimum "$minimum" --offset "$offset" --length "${chunk_gib}G" --verbose / || {
      result=$?
      [[ -z $cursor ]] || printf 'Manual trim stopped at %s GiB; the next run resumes there\n' "$((offset/1024/1024/1024))" >&2
      return "$result"
    }
    offset=$((offset + chunk_bytes))
    if [[ -n $cursor ]]; then printf '%s\n' "$offset" > "$cursor" || return 2; fi
  done
  if [[ -n $cursor && -e $cursor ]]; then rm -- "$cursor" || return 2; fi
}

main() {
  local layout
  layout=$(guest_disk_layout) || { echo 'wsl-trim-guard: unknown or partial guest root; refusing legacy maintenance' >&2; return 1; }
  if [[ $layout == enrolled ]]; then
    echo 'wsl-trim-guard: enrolled NBD root; arch-online-reclaim owns online reclaim (no legacy trim)' >&2
    case "$#:${1-}" in
      1:scheduled) return 0 ;;
      1:check) /usr/bin/systemctl is-active --quiet arch-online-reconnect.service && /usr/bin/systemctl is-active --quiet arch-online-reclaim.timer; return $? ;;
      *) return 1 ;;
    esac
  fi
  if [[ ${1-} == legacy-eligible ]]; then
    conventional_host "${2-}"; return $?
  fi
  conventional_host || { echo 'wsl-trim-guard: conventional Arch VHDX ownership not verified' >&2; return 1; }
  case "$#:${1-}" in
    1:check)
      guard
      ;;
    1:scheduled|1:manual|2:chunk)
      if [[ -f /etc/systemd/system/arch-retain-blocks.service ]]; then
        printf 'Arch retains freed blocks for Linux reuse. Root-disk reclaim requires offline maintenance.\n' >&2
        [[ $1 == scheduled ]]
        return $?
      fi
      if (( EUID != 0 )); then
        printf 'wsl-trim-guard: trim requires root\n' >&2
        return 2
      fi
      if [[ $1 == scheduled ]]; then
        local status=0
        sweep 64M 64 9>>/run/wsl-trim-guard.lock || status=$?
        if (( status == 1 )); then
          return 0
        fi
        return "$status"
      fi
      if [[ $1 == manual ]]; then
        sweep 1M 8 /run/wsl-trim-guard.manual-offset 9>>/run/wsl-trim-guard.lock
        return $?
      fi
      if ! [[ $2 =~ ^(0|[1-9][0-9]{0,3})$ ]] || (( $2 > 960 || $2 % 64 != 0 )); then
        printf 'wsl-trim-guard: invalid chunk offset\n' >&2
        return 2
      fi
      guarded_trim chunk --offset "${2}G" --length 64G / 9>>/run/wsl-trim-guard.lock
      ;;
    *)
      printf 'usage: %s {check|manual|scheduled|chunk OFFSET_GIB}\n' "$0" >&2
      return 2
      ;;
  esac
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
  main "$@"
fi
