#!/bin/sh

# {{{ common

# if file_exists file; then
file_exists() {
  [ -e "$1" ]
}
# if is_command_present abc; then
is_command_present() {
  command -v "$1" > /dev/null 2>&1
}
# if arg_is_present $A; then
is_arg_present() {
  [ "x$1" != "x" ]
}
# }}}

# {{{ 'is_in_*' functions

is_in_herdr() {
  is_arg_present "$HERDR_ENV"
}

# }}}

# {{{ other

# removes nonexistent directories from an array
#   zsh.sourceforge.net/Contrib/startup/users/debbiep/dot.zshenv
rationalize_path () {
    local element
    local build
    build=()
    eval '
    foreach element in "$'"$1"'[@]"
    do
        if [[ -d "$element" ]]
        then
            build=("$build[@]" "$element")
        fi
    done
    '"$1"'=( "$build[@]" )
    '
}

_write_completion_cache() {
  local bin=$1 cache=$2 tmpdir tmp
  shift 2
  command mkdir -p -- ${cache:h} || return
  tmpdir=$(command mktemp -d "${cache}.XXXXXXXX") || return
  tmp=$tmpdir/${cache:t}
  {
    { print -r -- "# $bin" && command "$@"; } >| "$tmp" || return
    zcompile -R "$tmp" 2>/dev/null
    command rm -f -- "$cache.zwc"
    command mv -f -- "$tmp" "$cache" || return
    if [[ -f $tmp.zwc ]]; then
      command mv -f -- "$tmp.zwc" "$cache.zwc"
    fi
    return 0
  } always {
    command rm -f -- "$tmp" "$tmp.zwc"
    command rmdir -- "$tmpdir"
  }
}

_source_completion_ready() {
  local fd=$1 cache
  zle -F "$fd"
  IFS= read -r -u "$fd" cache
  exec {fd}<&-
  if [[ -n $cache ]]; then
    source "$cache"
  fi
}

source_completion() {
  local async fd
  if [[ $1 == -a ]]; then
    async=1
    shift
  fi
  local bin=${commands[$1]:A} cache=${XDG_CACHE_HOME:-$HOME/.cache}/zsh/$1-completion.zsh line
  [[ -r $cache ]] && read -r line < "$cache"
  # nix store files all have mtime 1, so -nt alone never sees an upgrade
  if [[ $line != "# $bin" || $bin -nt $cache ]]; then
    if [[ -n $async && -o zle ]]; then
      exec {fd}< <(_write_completion_cache "$bin" "$cache" "$@" && print -r -- "$cache")
      zle -F "$fd" _source_completion_ready
      return
    fi
    _write_completion_cache "$bin" "$cache" "$@" || return
  fi
  source "$cache"
}

# writes the active gh token into ~/.config/nix/extra.conf so flake
# fetches use the authenticated GitHub rate limit (5000/hr vs 60/hr)
# re-run after `gh auth switch` or when the token rotates
nix-refresh-token() {
  if ! is_command_present gh; then
    echo "nix-refresh-token: gh not installed" >&2
    return 1
  fi
  local token
  token="$(gh auth token 2>/dev/null)"
  if [ -z "$token" ]; then
    echo "nix-refresh-token: not authenticated (run \`gh auth login\`)" >&2
    return 1
  fi
  mkdir -p "$HOME/.config/nix"
  print -r -- "access-tokens = github.com=$token" > "$HOME/.config/nix/extra.conf"
  chmod 600 "$HOME/.config/nix/extra.conf"
  echo "nix-refresh-token: wrote $HOME/.config/nix/extra.conf"
}

# kills anyone who is using the given port
#   github.com/kevinSuttle/dotfiles/commit/9458141f40094d96952adc7c423cbdddeb909a81#commitcomment-4953601
free_port() {
  if ! is_arg_present "$1"; then
    echo "Usage: free_port [numeric port identifier]" >&2
    return 1
  fi
  lsof -i TCP:$1 | awk '/LISTEN/{print $2}' | xargs kill -9
}

# switches local git authorship and gpg signing for the current repo
# profiles come from GAUTH_<KEY>_{NAME,EMAIL,GH_USER,SSH_KEY,SIGN,ALIASES} env vars
# `gauth` prints current author, `gauth <profile>` switches
gauth() {
  if ! git rev-parse --show-toplevel >/dev/null 2>&1; then
    echo "gauth: not a git repository" >&2
    return 1
  fi

  # discover available profiles from GAUTH_*_EMAIL env vars
  local -a profiles
  local var
  for var in ${(M)${(k)parameters}:#GAUTH_*_EMAIL}; do
    profiles+=("${${var#GAUTH_}%_EMAIL}")
  done

  local key name email sign
  case "$1" in
    "") ;;
    -h|--help)
      echo "usage: gauth [${(j:|:)${(L)profiles}}]" >&2
      return 0
      ;;
    *)
      # match argument against profile names or aliases (case-insensitive)
      local arg="${(U)1}" candidate alias_var
      for candidate in $profiles; do
        if [ "$candidate" = "$arg" ]; then
          key="$candidate"; break
        fi
        alias_var="GAUTH_${candidate}_ALIASES"
        if [[ " ${(L)${(P)alias_var}} " == *" ${(L)1} "* ]]; then
          key="$candidate"; break
        fi
      done
      if [ -z "$key" ]; then
        echo "gauth: unknown profile '$1' (try: ${(j:, :)${(L)profiles}})" >&2
        return 1
      fi
      ;;
  esac
  if [ -n "$key" ]; then
    local var_name="GAUTH_${key}_NAME" var_email="GAUTH_${key}_EMAIL" var_gh="GAUTH_${key}_GH_USER" var_ssh="GAUTH_${key}_SSH_KEY" var_sign="GAUTH_${key}_SIGN"
    name="${(P)var_name}"
    email="${(P)var_email}"
    local gh_user="${(P)var_gh}"
    local ssh_key="${(P)var_ssh}"
    sign="${(P)var_sign:-true}"
    if [ -z "$name" ] || [ -z "$email" ]; then
      echo "gauth: $var_name / $var_email not set (machine-based.zshenv)" >&2
      return 1
    fi
    git config user.name "$name"
    git config user.email "$email"
    git config commit.gpgsign "$sign"
    if [ -n "$ssh_key" ]; then
      git config core.sshCommand "ssh -i ${ssh_key} -o IdentitiesOnly=yes -o ControlPath=$HOME/.ssh/agent/cm-%C-${ssh_key:t}"
    else
      git config --unset core.sshCommand 2>/dev/null
    fi
    if [ -n "$gh_user" ] && is_command_present gh; then
      gh auth switch -u "$gh_user" 2>&1 | sed 's/^/gauth: gh: /' >&2
    fi
  fi
  [ "$(git config commit.gpgsign)" = "true" ] && sign=" [signed]" || sign=" [unsigned]"
  local gh_active=""
  if is_command_present gh; then
    gh_active="$(gh auth status --active 2>/dev/null | awk '/Logged in to .* account/ {print $7; exit}')"
    [ -n "$gh_active" ] && gh_active=" gh:$gh_active"
  fi
  local ssh_info=""
  local current_ssh="$(git config core.sshCommand)"
  if [ -n "$current_ssh" ]; then
    ssh_info=" ssh:$(echo "$current_ssh" | grep -oE '\-i [^ ]+' | awk '{print $2}')"
  fi
  printf "%s <%s>%s%s%s\n" \
    "$(git config user.name)" \
    "$(git config user.email)" \
    "$sign" \
    "$gh_active" \
    "$ssh_info"
}

# caches the credentials a commit or push needs, so neither stops to ask later:
# signs an empty payload to prime gpg-agent (7-day TTL, see gnupg/gpg-agent.conf
# in home.nix) and ssh-adds every key a gauth profile declares
unlock() {
  local rc=0 key var ssh_key fp loaded

  key="$(git config user.signingkey 2>/dev/null)"
  if [ -z "$key" ]; then
    echo "unlock: user.signingkey not set, skipping gpg" >&2
    rc=1
  elif gpg --local-user "$key" --sign --output /dev/null < /dev/null; then
    echo "unlock: gpg $key cached"
  else
    rc=1
  fi

  if [ -z "$SSH_AUTH_SOCK" ]; then
    echo "unlock: no ssh-agent running, skipping ssh keys" >&2
    return 1
  fi

  loaded="$(ssh-add -l 2>/dev/null)"
  for var in ${(M)${(k)parameters}:#GAUTH_*_SSH_KEY}; do
    ssh_key="${(P)var}"
    [ -f "$ssh_key" ] || continue
    # compare fingerprints so an already-loaded key is not re-prompted
    fp="$(ssh-keygen -lf "$ssh_key" 2>/dev/null | awk '{print $2}')"
    if [ -n "$fp" ] && print -r -- "$loaded" | grep -qF "$fp"; then
      echo "unlock: ssh ${ssh_key:t} already loaded"
    else
      ssh-add "$ssh_key" || rc=1
    fi
  done

  return $rc
}

# wraps git so `git co <branch>` cd's into an existing worktree for that branch
# (git aliases run in a subshell and cannot change the parent shell's cwd, so the
# behavior lives here while `co` and `wt-path` stay declared in git/config)
git() {
  if [ "$1" = "co" ] && [ -n "$2" ] && [ "${2#-}" = "$2" ]; then
    local wt
    wt="$(command git wt-path "$2" 2>/dev/null)"
    if [ -n "$wt" ] && [ -d "$wt" ]; then
      cd -- "$wt"
      return
    fi
    if [ -n "$wt" ]; then
      # porcelain claims a worktree at $wt but the directory is gone (e.g. a
      # locked --lock worktree under /tmp that got wiped - lock survives prune).
      # release it so the branch becomes checkout-able in place
      command git worktree unlock "$wt" 2>/dev/null
      command git worktree remove --force "$wt" 2>/dev/null
    fi
    # plus drop any plain-prunable entries holding the branch
    command git worktree prune 2>/dev/null
  fi
  command git "$@"
}

# }}}


# {{{ agf

# wraps agf so resume can cd in the current shell (agf runs as a subprocess and
# cannot change the parent shell's cwd; it hands back a command file which this
# wrapper evals - body mirrors `agf init zsh` output)
function agf() {
  local tmpfile
  tmpfile="$(mktemp)" || return 1
  AGF_CMD_FILE="$tmpfile" command agf "$@"
  local ret=$?
  if [ $ret -eq 0 ] && [ -f "$tmpfile" ]; then
    local result
    result="$(cat "$tmpfile")"
    if [ -n "$result" ]; then
      eval "$result"
      ret=$?
    fi
  fi
  rm -f "$tmpfile"
  return $ret
}

# }}}
