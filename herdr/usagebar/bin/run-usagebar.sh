#!/bin/bash
# Resolve the usagebar binary: env override, sibling build, the nix-linked
# binary in the registered install dir, then PATH.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

# the herdr server keeps the env it started with, so a key added later is read from the machine file
machine_env="${ZDOTDIR:-$HOME/.config/zsh}/machine-based.zshenv"
if [[ -z "${OPENCODE_API_KEY:-}" && -r "$machine_env" ]] && command -v zsh >/dev/null 2>&1; then
  OPENCODE_API_KEY="$(zsh -fc 'source "$1" >/dev/null 2>&1; print -rn -- "${OPENCODE_API_KEY:-}"' zsh "$machine_env" 2>/dev/null || true)"
  if [[ -n "$OPENCODE_API_KEY" ]]; then
    export OPENCODE_API_KEY
  fi
fi

if [[ -n "${USAGEBAR_BIN:-}" && -x "$USAGEBAR_BIN" ]]; then
  exec "$USAGEBAR_BIN" "$@"
fi
if [[ -x "$ROOT/bin/usagebar" ]]; then
  exec "$ROOT/bin/usagebar" "$@"
fi
# herdr plugin link canonicalizes a symlinked plugin dir to its source
# checkout, so the binary the linkHerdrUsagebar activation drops into
# ~/.config/herdr/usagebar is not under ROOT here
if [[ -x "$HOME/.config/herdr/usagebar/bin/usagebar" ]]; then
  exec "$HOME/.config/herdr/usagebar/bin/usagebar" "$@"
fi
if command -v usagebar >/dev/null 2>&1; then
  exec usagebar "$@"
fi
echo "usagebar: binary not found. Run: make build  (or set USAGEBAR_BIN)" >&2
exit 127
