# Read-only admission check before any of the three scheduled writers.
set -euo pipefail
mode=$1
mount=$2
letter=$3
mountvol=$4
repo=$mount/wsl-backups/restic
conf=$HOME/.config/restic
die() { echo "Backup destination: $*" >&2; exit 1; }

[[ ! -e $HOME/.local/state/wsl-backup.paused ]] || die 'paused by owner'
[[ $(findmnt -n -o SOURCE -M "$mount") == "$letter":\\ ]] || die "expected mounted Windows $letter: root"
case $(findmnt -n -o FSTYPE -M "$mount") in 9p|drvfs) ;; *) die 'not a Windows drive mount';; esac
[[ $(realpath -e "$repo/config") == "$repo/config" && $(findmnt -n -o TARGET -T "$repo/config") == "$mount" ]] || die 'unexpected repository path or submount'

# Kept OUTSIDE the repository; never trust an identity read from the target alone.
enrollment=$(cat "$conf/destination") || die 'no owner enrollment'
guid='[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}'
[[ $enrollment =~ ^($guid)\ ([a-f0-9]{64})\ ([1-9][0-9]{0,5})$ ]] || die 'expected: Windows volume GUID, full repository ID, positive write budget in GiB'
volume=${BASH_REMATCH[1]} expected=${BASH_REMATCH[2]} budget=${BASH_REMATCH[3]}
# mountvol /L only queries the drive letter. Compare its entire path, not a
# substring of diagnostic output; drive letters alone can be reassigned.
actual_volume=$("$mountvol" "$letter":\\ /L | tr -d '[:space:]') || die 'cannot identify Windows volume'
[[ ${actual_volume,,} == "\\\\?\\volume{$volume}\\" ]] || die 'Windows volume differs from enrollment'
actual=$(restic --no-cache --no-lock -r "$repo" --password-file "$conf/password" cat config | jq -er '.id') || die 'cannot authenticate repository'
[[ $expected == "$actual" ]] || die 'repository ID differs from enrollment'

gib=$((1024 ** 3))
required=$((budget * gib))
if [[ $mode == archive ]]; then
  # Conservative even if the copy includes the whole repo and tar cannot
  # reclaim its inputs as it goes. Allow an extra GiB for pack/tar overhead.
  size=$(du -sb -- "$repo" | cut -f1)
  staging=$((2 * size + gib))
  if (( staging > required )); then required=$staging; fi
elif [[ $mode != write ]]; then die 'unknown writer'; fi
available=$(df -B1 --output=avail "$mount" | tail -1)
reserve=1
if [[ $letter == D ]]; then reserve=24; fi
(( available >= reserve * gib + required )) || die "insufficient space: need $required bytes above the $reserve GiB reserve on $letter:"
