# Invoked by wsl-backup-archive.service after its mount and pause checks.
set -euo pipefail
dir=$1
home=$2
pw=$home/.config/restic/password
work=$(mktemp -d "$dir/.archive-work.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT

target=(restic --no-cache -r "$work/repo" --password-file "$pw")
source_args=(--from-repo "$dir/restic" --from-password-file "$pw")
snapshot=$(restic --no-cache -r "$dir/restic" --password-file "$pw" --retry-lock 1h snapshots \
  --json --path "$home" --tag wsl-home-complete --group-by '' --latest 1 |
  jq -er 'if length == 1 then .[0].id else error("no success-tagged home snapshot to archive") end')
"${target[@]}" init "${source_args[@]}" --copy-chunker-params
"${target[@]}" copy "${source_args[@]}" --retry-lock 1h "$snapshot"
"${target[@]}" check
if [[ -f $dir/wslconfig ]]; then cp "$dir/wslconfig" "$work/wslconfig"; else touch "$work/wslconfig"; fi

# Consume only our throwaway copy as it is packed. ENOSPC or interruption
# must never cost the previous archive. Publish with a same-volume rename.
tar --remove-files -cf "$work/archive.tar" -C "$work" wslconfig repo
tar -tf "$work/archive.tar" >/dev/null
mv -fT "$work/archive.tar" "$dir/wsl-backup.tar"
