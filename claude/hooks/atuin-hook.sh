#!/bin/sh
# exits quietly without atuin, so dropping it from home.nix leaves no hook errors

PATH="$HOME/.nix-profile/bin:$PATH"

command -v atuin-agents >/dev/null 2>&1 || exit 0
if [ "$1" = codex ]; then
  exec python3 "${0%/*}/atuin-codex.py"
fi

exec atuin-agents hook "$1"
