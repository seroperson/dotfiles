#!/usr/bin/bash
set -euo pipefail

helper=$(dirname "$(readlink -f "$0")")/wsl-trim-guard.sh
source "$helper"

windows_pressure() {
  if [[ $measurement == unavailable ]]; then
    return 124
  fi
  printf '%s\n' "$measurement"
}

trim_lock() { [[ $lock_state == available ]]; }
discard() { printf 'mock discard %s\n' "$*"; }

expect_trim() {
  local measurement=$1 lock_state=$2 expected=$3 result=0 output
  output=$(guarded_trim scheduled --minimum 64M --verbose / 2>&1) || result=$?
  if [[ $expected == allowed ]]; then
    [[ $result == 0 && $output == *'mock discard --minimum 64M --verbose /'* ]]
  else
    [[ $result == 1 && $output == *"$expected"* && $output != *'mock discard'* ]]
  fi
}

expect_trim $'211999 85\r' available allowed
expect_trim '212000 10' available 'VHDX metadata 212000 bytes'
expect_trim '262144 80' available 'VHDX metadata 262144 bytes'
expect_trim '211999 86' available 'Windows commit 86%'
expect_trim unavailable available 'query unavailable'
expect_trim '211999' available unreadable
expect_trim $'211999 80\n211999 80' available unreadable
expect_trim '262145 1' available 'out of range'
expect_trim '211999 101' available 'out of range'
expect_trim '211999 80' busy 'lock unavailable'
printf 'mocked scheduled trim decisions passed\n'
(
  lock_state=available
  measurement='215000 50'
  pack_metadata() { measurement='198000 50'; }
  guarded_trim manual --verbose / > /dev/null
  measurement='215000 50'
  pack_metadata() { measurement='198000 50'; return 2; }
  guarded_trim manual --verbose / > /dev/null
  measurement='215000 50'
  pack_metadata() { return 0; }
  if guarded_trim manual --verbose /; then exit 1; fi
  measurement='215000 95'
  pack_metadata() { exit 3; }
  if guarded_trim manual --verbose /; then exit 1; fi
)

(
  root_size() { echo $((3*64*1024*1024*1024)); }
  trim_lock() { return 0; }
  calls=0
  guard() { ((++calls < 2)); }
  discard() { echo "trim $*"; }
  status=0
  sweep 1M 8 > /dev/null || status=$?
  [[ $calls == 2 && $status == 1 ]]
)
printf 'sliced trim stops before the next discard when pressure rises\n'
(
  root_size() { echo $((17*1024*1024*1024)); }
  guarded_trim() { shift; printf '%s\n' "$*"; }
  output=$(sweep 1M 8)
  [[ $output == $'--minimum 1M --offset 0 --length 8G --verbose /\n--minimum 1M --offset 8589934592 --length 8G --verbose /\n--minimum 1M --offset 17179869184 --length 8G --verbose /' ]]
)
(
  cursor=$(mktemp)
  trap '[[ ! -e $cursor ]] || rm -- "$cursor"' EXIT
  root_size() { echo $((16*1024*1024*1024)); }
  trim_lock() { return 0; }
  guarded_trim() { [[ $5 == 0 ]]; }
  status=0
  sweep 1M 8 "$cursor" || status=$?
  [[ $status == 1 && $(cat "$cursor") == 8589934592 ]]
  guarded_trim() { [[ $5 == 8589934592 ]]; }
  sweep 1M 8 "$cursor"
  [[ ! -e $cursor ]]
)
(
  tree=$(mktemp -d)
  trap 'find "$tree" -depth -delete' EXIT
  id=arch-store-0123456789abcdef0123456789abcdef
  mkdir -p "$tree/etc" "$tree/sys/class/block/nbd0"
  [[ $(classify_guest_root '/dev/sdc ext4' "$tree") == conventional ]]
  ! classify_guest_root 'overlay overlay' "$tree" || exit 1
  ! classify_guest_root '/dev/nbd0 ext4' "$tree" 2>/dev/null || exit 1
  echo "$id" > "$tree/etc/arch-online-storage-id"
  ! classify_guest_root '/dev/sdc ext4' "$tree" || exit 1
  echo wrong > "$tree/sys/class/block/nbd0/backend"
  ! classify_guest_root '/dev/nbd0 ext4' "$tree" || exit 1
  echo "$id" > "$tree/sys/class/block/nbd0/backend"
  [[ $(classify_guest_root '/dev/nbd0 ext4' "$tree") == enrolled ]]

  guest_disk_layout() { classify_guest_root '/dev/nbd0 ext4' "$tree"; }
  conventional_host() { echo 'unexpected host query'; return 99; }
  for mode in manual 'chunk 0' legacy-eligible scheduled; do
    status=0
    output=$(main $mode 2>&1) || status=$?
    [[ $output == *'arch-online-reclaim'* && $output != *'unexpected host query'* ]]
    if [[ $mode == scheduled ]]; then [[ $status == 0 ]]; else [[ $status == 1 ]]; fi
  done
  rm "$tree/etc/arch-online-storage-id"
  ! main scheduled 2>/dev/null || exit 1
  guest_disk_layout() { echo conventional; }
  ! main check >/dev/null 2>&1 || exit 1
)
printf 'enrolled, partial and unverified layouts never reach conventional trim\n'
if (( $# == 0 )); then exit 0; fi
sudo() {
  [[ $# == 4 && $1 == -n && $2 == /usr/local/libexec/wsl-trim-guard && $3 == chunk ]] || return 2
  printf 'guard called for %s GiB\n' "$4"
  source "$helper"
  trim_lock() { return 0; }
  discard() { printf 'mock discard %s\n' "$*"; }
  case "$4" in
    0) windows_pressure() { printf '211999 85\n'; } ;;
    64) windows_pressure() { return 124; } ;;
    *) return 2 ;;
  esac
  guarded_trim chunk --offset "${4}G" --length 64G /
}

export helper
export -f sudo
output=$(/usr/bin/bash "$1")
[[ $(printf '%s\n' "$output" | grep -c 'guard called for ') == 2 ]]
[[ $output == *'mock discard --offset 0G --length 64G /'* ]]
[[ $output == *'query unavailable'* && $output == *'stop at 64G'* ]]
[[ $(printf '%s\n' "$output" | grep -c '^mock discard ') == 1 ]]
printf 'chunk launcher rechecks pressure and stops on interop loss\n'
