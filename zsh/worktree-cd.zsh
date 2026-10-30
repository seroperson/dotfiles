#!/bin/zsh

# Offers the current repo's worktrees as the first `cd` completions, ordered by
# the newest tracked-or-untracked (non-ignored) file inside each one.
#
# Finding that timestamp means statting every file of every worktree, which is
# far too slow to do per keystroke - a 25-worktree repo takes ~3s sequentially.
# So the scan runs parallel across worktrees (~100ms) and lands in a per-repo
# cache: cold cache blocks once, a stale one refreshes in the background.

_wt_cd_ttl=30

# path of the cache file for the repo we are standing in, empty if not in one
_wt_cd_cache_path() {
  local common
  common=$(command git rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || return 1
  [[ -n $common ]] || return 1
  print -r -- "${XDG_CACHE_HOME:-$HOME/.cache}/zsh/worktree-cd/${common//\//%}"
}

# writes "<mtime>\t<path>" lines, newest first
_wt_cd_refresh() {
  local cache=$1 tmp
  local -a wts
  wts=(${(f)"$(command git worktree list --porcelain 2>/dev/null |
    command awk '/^worktree /{ print substr($0, 10) }')"})
  (( $#wts )) || return 1

  # BSD stat has no -c; pick the format once instead of per worktree
  local fmt='-c%Y'
  command stat -c%Y . >/dev/null 2>&1 || fmt='-f%m'

  command mkdir -p ${cache:h} || return 1
  # zsh-autocomplete kills its async completion workers on every keystroke, which
  # can orphan a refresh between the write and the mv - sweep what it left behind
  command rm -f -- $cache.*(N.mm+5)
  # overlapping refreshes from one shell share its $$, so only mktemp names are unique
  tmp=$(command mktemp -- $cache.XXXXXX) || return 1
  # -I makes xargs split on lines, so worktree paths may contain spaces
  print -rl -- $wts | command xargs -P 8 -I{} sh -c '
    cd "$2" 2>/dev/null || exit 0
    t=$(git ls-files -z --cached --others --exclude-standard 2>/dev/null |
      xargs -0 stat "$1" 2>/dev/null | sort -rn | head -1)
    [ -n "$t" ] && printf "%s\t%s\n" "$t" "$2"
  ' _ "$fmt" {} | command sort -rn >| $tmp
  command mv -f $tmp $cache
}

_cd_worktrees() {
  # only while completing a bare name - paths, ~names and `cd -` belong to _cd
  [[ -n $PREFIX$SUFFIX && $PREFIX$SUFFIX != [[:alnum:]_]* ]] && return 1

  local cache
  cache=$(_wt_cd_cache_path) || return 1

  local -a st
  if ! zstat -A st +mtime -- $cache 2>/dev/null; then
    _wt_cd_refresh $cache || return 1
  elif (( EPOCHSECONDS - st[1] > _wt_cd_ttl )); then
    # claims this refresh, so completions until it lands don't each start another
    command touch -- $cache
    # zasync kills the worker's whole process group and reads its stdout to EOF; a job-control zsh gives the refresh its own group
    command zsh -fmc "_wt_cd_refresh() { $functions[_wt_cd_refresh] }; _wt_cd_refresh \$1 &!" zsh $cache </dev/null >/dev/null 2>&1
  fi

  local line wt ret=1
  local -a disp
  for line in ${(f)"$(<$cache)"}; do
    wt=${line#*$'\t'}
    [[ -d $wt && $wt != $PWD ]] || continue
    # -P (not -p) so the leading directory is inserted but never has to be typed;
    # -d keeps the list showing the bare worktree name rather than the full path
    disp=("${wt:t}")
    compadd -V worktrees -X 'worktree' -P "${(q)${wt:h}}/" -d disp -- "${wt:t}" && ret=0
  done
  return ret
}

_cd_with_worktrees() {
  local ret=1
  _cd_worktrees && ret=0
  _cd "$@" && ret=0
  return ret
}

zmodload -F zsh/stat b:zstat
zmodload -F zsh/datetime p:EPOCHSECONDS
autoload -Uz _cd
compdef _cd_with_worktrees cd
