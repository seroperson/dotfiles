#!/bin/zsh

_herdr_cache="${XDG_CACHE_HOME:-$HOME/.cache}/zsh/herdr-completion.zsh"
_herdr_bin="$(command -v herdr)"

if [[ ! -f "$_herdr_cache" || "$_herdr_bin" -nt "$_herdr_cache" ]]; then
  mkdir -p "${_herdr_cache:h}"
  command herdr completion zsh > "$_herdr_cache"
  zcompile -R "$_herdr_cache" 2>/dev/null
fi

source "$_herdr_cache"

unset _herdr_cache _herdr_bin
