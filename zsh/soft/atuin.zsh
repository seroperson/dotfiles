#!/bin/zsh

source_completion atuin init zsh --disable-up-arrow --disable-ctrl-r --disable-ai

# the init puts atuin first, an exec per suggestion; the history strategy answers in-process
ZSH_AUTOSUGGEST_STRATEGY=(${ZSH_AUTOSUGGEST_STRATEGY:#atuin})

# atuin's preexec blocks every command on an `atuin history start` exec; run it alongside the command instead
if (( $+functions[_atuin_preexec] && $+functions[_atuin_precmd] )); then
  add-zsh-hook -d preexec _atuin_preexec
  add-zsh-hook -d precmd _atuin_precmd
  typeset -gi _ATUIN_START_FD
  typeset -g _ATUIN_START_TIME

  _atuin_async_preexec() {
    exec {_ATUIN_START_FD}< <(ATUIN_SHELL=zsh atuin history start --hook -- "$1" </dev/null 2>/dev/null)
    _ATUIN_START_TIME=$EPOCHREALTIME
  }

  _atuin_async_precmd() {
    local exit=$? duration
    (( _ATUIN_START_FD )) || return
    printf -v duration %.0f $(( (EPOCHREALTIME - _ATUIN_START_TIME) * 1e9 ))
    {
      local id
      read -ru $_ATUIN_START_FD id && atuin history end --hook --exit $exit --duration=$duration -- $id
    } </dev/null &>/dev/null &!
    exec {_ATUIN_START_FD}<&-
    _ATUIN_START_FD=0
  }

  add-zsh-hook preexec _atuin_async_preexec
  add-zsh-hook precmd _atuin_async_precmd
fi
