#!/bin/sh
# exits quietly without atuin, so dropping it from home.nix leaves no hook errors

PATH="$HOME/.nix-profile/bin:$PATH"

command -v atuin-agents >/dev/null 2>&1 || exit 0
exec atuin-agents hook "$1"
