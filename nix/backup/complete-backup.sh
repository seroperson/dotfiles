# Home Manager invokes this as the configured restic executable
set -euo pipefail
if [[ ${1:-} != backup ]]; then exec restic "$@"; fi

# Exit 3 still creates a snapshot. Only a zero exit and the ID from THIS
# invocation can authorize publication; never tag an after-the-fact 'latest'
id=$(restic --json "$@" | jq -ner '
  last(inputs | select(.message_type == "summary")) | .snapshot_id |
  select(type == "string" and test("^[0-9a-f]{64}$"))')
restic --retry-lock 1h tag --add wsl-home-complete "$id"
