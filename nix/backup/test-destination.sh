#!/usr/bin/env bash
# Real, tiny encrypted repo. Fake only drive/mount metadata and capacity.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
fixture=$(mktemp -d)
trap 'rm -rf -- "$fixture"' EXIT
export HOME=$fixture/home MOUNT=$fixture/drive
conf=$HOME/.config/restic repo=$MOUNT/wsl-backups/restic
mkdir -p "$conf" "$HOME/.local/state" "$repo" "$fixture/bin"
printf 'fixture only\n' > "$conf/password"
export RESTIC_PASSWORD_FILE=$conf/password
unset RESTIC_REPOSITORY RESTIC_PASSWORD
restic --no-cache -r "$repo" init >/dev/null
id=$(restic --no-cache --no-lock -r "$repo" cat config | jq -er .id)
restic --no-cache --no-lock -r "$repo" check >/dev/null
cat > "$fixture/bin/findmnt" <<'MOCK'
#!/usr/bin/env bash
case $3 in SOURCE) echo "$DRIVE";; FSTYPE) echo "$TYPE";; TARGET) echo "$TARGET";; *) exit 1;; esac
MOCK
printf '#!/usr/bin/env bash\necho "$SPACE"\n' > "$fixture/bin/df"
guid=12345678-1234-1234-1234-123456789abc
cat > "$fixture/bin/mountvol" <<'MOCK'
#!/usr/bin/env bash
[[ $1 == "$DRIVE" && $2 == /L ]] || exit 1
printf '    %s\r\n' "\\\\?\\Volume{$VOLUME}\\"
MOCK
export VOLUME=$guid
chmod +x "$fixture/bin/"*
export PATH=$fixture/bin:$PATH DRIVE='D:\' TYPE=9p TARGET=$MOUNT SPACE=$((25 * 1024**3))
check() { bash "$here/destination.sh" "${1:-write}" "$MOUNT" "${LETTER:-D}" "$fixture/bin/mountvol"; }
refuse() { if check "$@"; then echo 'accepted unsafe destination' >&2; exit 1; fi; }
refuse
printf '%s %s 1\n' "$guid" "$id" > "$conf/destination"
check
# Archive needs additional headroom proportional to staging even on tiny data.
refuse archive
SPACE=$((26 * 1024**3)) check archive
SPACE=$((25 * 1024**3 - 1)) refuse
LETTER=F refuse
LETTER=F DRIVE=F:\\ SPACE=$((2 * 1024**3)) check
TYPE=ext4 refuse
DRIVE='E:\' refuse
TARGET=/ refuse
VOLUME=aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa refuse
mv "$conf/password" "$conf/password.saved"
printf 'wrong fixture password\n' > "$conf/password"; refuse
mv -f "$conf/password.saved" "$conf/password"
printf '%s %064d 1\n' "$guid" 0 > "$conf/destination"; refuse
printf '%s %s 0\n' "$guid" "$id" > "$conf/destination"; refuse
printf '%s %s 1\n' "$guid" "$id" > "$conf/destination"
mv "$repo" "$MOUNT/repo"; ln -s "$MOUNT/repo" "$repo"; refuse
rm "$repo"; mv "$MOUNT/repo" "$repo"
touch "$HOME/.local/state/wsl-backup.paused"; refuse
printf 'PASS repo authentication and pin, mount/path identity, write and archive budgets, pause\n'
