#!/bin/zsh

# right-prompt segment that shows the active git authorship profile in git repos
# profiles are discovered from GAUTH_<KEY>_EMAIL env vars (see `gauth` in func.zsh)

# memoize the email->key and key->color maps so we don't scan (k)parameters per prompt
typeset -gA _GAUTH_EMAIL_MAP _GAUTH_COLOR_MAP
typeset -g _GAUTH_MAP_BUILT

_gauth_build_map() {
  local var key color_var
  _GAUTH_EMAIL_MAP=()
  _GAUTH_COLOR_MAP=()
  for var in ${(M)${(k)parameters}:#GAUTH_*_EMAIL}; do
    key="${${var#GAUTH_}%_EMAIL}"
    _GAUTH_EMAIL_MAP[${(P)var}]="$key"
    color_var="GAUTH_${key}_COLOR"
    _GAUTH_COLOR_MAP[$key]="${(P)color_var:-cyan}"
  done
  _GAUTH_MAP_BUILT=1
}

# takes the email, which inside a repo is looked up by the async git query below
typeset -g _MNML_GAUTH
mnml_gauth() {
  _MNML_GAUTH=
  local email=$1
  [ -z "$email" ] && return
  [ -z "$_GAUTH_MAP_BUILT" ] && _gauth_build_map
  local key="${_GAUTH_EMAIL_MAP[$email]}"
  if [ -n "$key" ]; then
    _MNML_GAUTH="%F{${_GAUTH_COLOR_MAP[$key]}}@${(L)key}%f"
  else
    _MNML_GAUTH="%F{yellow}@${email%%@*}%f"
  fi
}

# zimfw's `minimal` theme forks in PS1/RPS1 on every redraw; these variables replace its $(...) parts
typeset -gA _MNML_KEYMAP_CHARS=(vicmd $MNML_NORMAL_CHAR)
PS1=${PS1/'$(_prompt_mnml_keymap)'/'${_MNML_KEYMAP_CHARS[${KEYMAP:-main}]:-$MNML_INSERT_CHAR}'}

typeset -g _MNML_PWD
_mnml_pwd() { prompt-pwd _MNML_PWD }
add-zsh-hook chpwd _mnml_pwd
_mnml_pwd

RPS1=${RPS1/'$(prompt-pwd)'/'${_MNML_PWD}'}
RPS1='${_MNML_GAUTH} '$RPS1

# git-info costs ~4 git execs per prompt; run it in the background and redraw when it lands
add-zsh-hook -d precmd git-info
typeset -gi _MNML_GIT_FD
typeset -g _MNML_GIT_ROOT

_mnml_git_query() {
  if (( _MNML_GIT_FD )); then
    zle -F $_MNML_GIT_FD
    exec {_MNML_GIT_FD}<&-
    _MNML_GIT_FD=0
  fi
  local root=$PWD
  until [[ -e $root/.git ]]; do
    if [[ $root == / ]]; then
      _MNML_GIT_ROOT=
      git_info=()
      mnml_gauth "$(command git config --get user.email 2>/dev/null)"
      return
    fi
    root=${root:h}
  done
  # a result from another repo or worktree would name the wrong branch until the new one lands
  if [[ $root != $_MNML_GIT_ROOT ]]; then
    git_info=()
    _MNML_GAUTH=
    _MNML_GIT_ROOT=$root
  fi
  if [[ ! -o zle ]]; then
    git-info
    mnml_gauth "$(command git config --get user.email 2>/dev/null)"
    return
  fi
  exec {_MNML_GIT_FD}< <(
    git-info &>/dev/null
    local var
    print -r -- "git_info=( ${(@qqkv)git_info} )"
    for var in ${(M)${(k)parameters}:#__GIT_INFO_*}; do
      print -r -- "typeset -g $var=${(qq)${(P)var}}"
    done
    print -r -- "mnml_gauth ${(qq)$(command git config --get user.email 2>/dev/null)}"
  )
  zle -F $_MNML_GIT_FD _mnml_git_done
}

_mnml_git_done() {
  local reply
  IFS= read -rd '' -u $1 reply
  zle -F $1
  exec {_MNML_GIT_FD}<&-
  _MNML_GIT_FD=0
  eval "$reply"
  zle reset-prompt
}

add-zsh-hook precmd _mnml_git_query
