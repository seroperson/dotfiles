#!/bin/bash
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# --all keeps closed agents' providers visible (codex among them); the
# default hides any provider without an open pane
exec "$SCRIPT_DIR/run-usagebar.sh" limits --all "$@"
