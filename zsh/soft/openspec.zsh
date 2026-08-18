#!/bin/zsh

_openspec_cache="${XDG_CACHE_HOME:-$HOME/.cache}/zsh/openspec-completion.zsh"
_openspec_bin="$(command -v openspec)"

if [[ ! -f "$_openspec_cache" || "$_openspec_bin" -nt "$_openspec_cache" ]]; then
  mkdir -p "${_openspec_cache:h}"
  command openspec completion generate zsh > "$_openspec_cache"
  zcompile -R "$_openspec_cache" 2>/dev/null
fi

source "$_openspec_cache"

unset _openspec_cache _openspec_bin
