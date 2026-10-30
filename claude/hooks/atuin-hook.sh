#!/bin/sh
# exits quietly without atuin, so dropping it from home.nix leaves no hook errors

PATH="$HOME/.nix-profile/bin:$PATH"

command -v atuin >/dev/null 2>&1 || exit 0
exec atuin hook "$1"
