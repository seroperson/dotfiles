#!/usr/bin/env bash
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d "$here/.fixture.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
home="$work/home fixture"
dir="$work/media"
export TMPDIR=$work/tmp HOME=$home
unset RESTIC_PASSWORD RESTIC_REPOSITORY RESTIC_HOST RESTORE_SNAPSHOT
mkdir -p "$dir" "$TMPDIR" "$home/.config/restic" "$work/mock"
printf 'fixture password\n' > "$home/.config/restic/password"
printf 'logical data\n' > "$home/file"
export RESTIC_PASSWORD_FILE=$home/.config/restic/password
restic --no-cache -r "$dir/restic" init >/dev/null
printf '%s\n' "$home" > "$work/includes"
export RESTIC_REPOSITORY=$dir/restic RESTIC_CACHE_DIR=$work/cache
sed -n '/^restore_home_snapshot() {$/,/^}$/p' "$here/../../windows/restore-wsl.cmd" > "$work/restore-function"
# shellcheck source=/dev/null
source "$work/restore-function"
restic --no-cache backup --files-from="$work/includes" >/dev/null
legacy=$(restic --no-cache snapshots --json | jq -er '.[0].id')
if restore_home_snapshot "$dir/restic" "$home" "$work/legacy"; then echo 'Accepted an untagged latest' >&2; exit 1; fi
if (df() { printf 'Avail\n0\n'; }; RESTORE_SNAPSHOT=$legacy restore_home_snapshot "$dir/restic" "$home" "$work/too-small") 2>"$work/space-error"; then
  echo 'Restored despite insufficient free space' >&2; exit 1
fi
grep -q '^Need .* bytes on ' "$work/space-error"
[[ ! -e $work/too-small ]]
RESTORE_SNAPSHOT=$legacy restore_home_snapshot "$dir/restic" "$home" "$work/legacy" >/dev/null
cmp "$home/file" "$work/legacy$home/file"
if bash "$here/archive.sh" "$dir" "$home"; then echo 'Archived untagged latest' >&2; exit 1; fi
[[ ! -e $dir/wsl-backup.tar ]]
bash "$here/complete-backup.sh" backup --files-from="$work/includes" >/dev/null
cp "$home/file" "$work/good"
printf 'later partial backup\n' > "$home/file"
touch "$home/unreadable"
chmod 000 "$home/unreadable"
rc=0
bash "$here/complete-backup.sh" backup --files-from="$work/includes" >/dev/null || rc=$?
chmod 600 "$home/unreadable"
[[ $rc == 3 ]] || { echo "Expected partial exit 3 (run fixture without root), got $rc" >&2; exit 1; }
restic --no-cache snapshots --json --path "$home" | jq -e '
  length == 3 and ([.[] | select((.tags // []) | index("wsl-home-complete"))] | length == 1)' >/dev/null
printf 'unrelated\n' > "$work/other"
restic --no-cache -r "$dir/restic" backup "$work/other" >/dev/null
printf 'previous publication\n' > "$dir/wsl-backup.tar"
cp "$dir/wsl-backup.tar" "$work/before"
cat > "$work/mock/tar" <<'MOCK'
#!/usr/bin/env bash
printf 'partial archive' > "$3"
touch "$TMPDIR/tar-failed"
exit 1
MOCK
chmod +x "$work/mock/tar"
if PATH="$work/mock:$PATH" bash "$here/archive.sh" "$dir" "$home" >/dev/null; then
  echo 'tar failure reported success' >&2; exit 1
fi
[[ -f $TMPDIR/tar-failed ]]
cmp "$dir/wsl-backup.tar" "$work/before"
bash "$here/archive.sh" "$dir" "$home" >/dev/null
mkdir "$work/unpacked"
tar -xf "$dir/wsl-backup.tar" -C "$work/unpacked"
restore_home_snapshot "$work/unpacked/repo" "$home" "$work/restore" >/dev/null
cmp "$work/good" "$work/restore$home/file"
[[ ! -e $work/restore$work/other ]]
[[ -z $(find "$dir" -maxdepth 1 -name '.archive-work.*' -print -quit) ]]
printf 'PASS archive retains previous publication on failure; verified scoped restore of previous complete snapshot after exit 3\n'
