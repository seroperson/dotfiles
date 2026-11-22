#!/bin/sh
# exits quietly without atuin, so dropping it from home.nix leaves no hook errors

PATH="$HOME/.nix-profile/bin:$PATH"

command -v atuin-agents >/dev/null 2>&1 || exit 0
if [ "$1" = codex ]; then
  # History capture must finish before Codex's ten-second hook deadline
  timeout -k 1s 5s atuin-agents hook "$1" && exit 0
  status=$?
  case "$status" in
    124|137) exit 0 ;;
    *) exit "$status" ;;
  esac
fi

exec atuin-agents hook "$1"
