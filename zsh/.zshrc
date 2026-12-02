#!/bin/zsh

# Load home-manager session variables (e.g. NO_PROXY)
[ -f "$HOME/.nix-profile/etc/profile.d/hm-session-vars.sh" ] && source "$HOME/.nix-profile/etc/profile.d/hm-session-vars.sh"

case `uname` in
  'Linux') OS='lin' ;;
  'Darwin') OS='osx' ;;
  'FreeBSD') OS='bsd' ;;
  *) OS='unk' ;;
esac

# Raise the soft file-descriptor limit. macOS GUI shells inherit launchd's
# default of 256, which zsh-autocomplete + zsh-autosuggestions exhaust almost
# instantly (zpty/sysopen/zselect per keystroke) -> "too many open files" and
# `sysopen ... /dev/fd/-1`. Bump well under the per-process kernel cap
# (kern.maxfilesperproc). Only ever raise; no-op where the limit is already high
# (e.g. Linux). The hard limit is unlimited here, so this needs no privilege.
if [ "$(ulimit -Sn)" -lt 10240 ]; then
  ulimit -Sn 10240 2>/dev/null
fi

include_source() {
  [ -f "$ZDOTDIR/$1" ] && source "$ZDOTDIR/$1"
  [ "x$2" != "x" ] && include_source $2
}

include_source "func.zsh" "func.$OS.zsh"


# {{{ zimfw configuration

ZIM_HOME=$XDG_DATA_HOME/zim

# Download zimfw plugin manager if missing
if [[ ! -e ${ZIM_HOME}/zimfw.zsh ]]; then
  curl -fsSL --create-dirs -o ${ZIM_HOME}/zimfw.zsh \
    https://github.com/zimfw/zimfw/releases/latest/download/zimfw.zsh
fi

# Install missing modules, and update ${ZIM_HOME}/init.zsh if missing or outdated
if [[ ! ${ZIM_HOME}/init.zsh -nt ${ZDOTDIR}/.zimrc ]]; then
  source ${ZIM_HOME}/zimfw.zsh init -q
fi

# keep the systemd agent .zshenv points at instead of starting a private one
[ "$OS" = lin ] && zstyle ':omz:plugins:ssh-agent' honor-existing yes
# skips the ssh-add probe at startup (~10ms) - `unlock` adds the keys and none have the default names it looks for
[ "$OS" = lin ] && zstyle ':omz:plugins:ssh-agent' lazy yes

source ${ZIM_HOME}/init.zsh

# autosuggestions wraps every widget in its first precmd (~37ms); do it after the first prompt instead
add-zsh-hook -d precmd _zsh_autosuggest_start
zsh-defer -a +1 +2 _zsh_autosuggest_start

# compinit (run by zsh-autocomplete) sources this dump every start; a fresh .zwc beside it halves that
zsh-defer -a +1 +2 -c '[[ -f $_comp_dumpfile && ! $_comp_dumpfile.zwc -nt $_comp_dumpfile ]] && zcompile -R $_comp_dumpfile'

# Defer-source plugins we don't need on the first prompt (saves ~13ms sync)
# zaw widgets are bound in bindkey.zsh and only
# resolve at key-press time, so the binding survives the deferred load.
# fpath + autoload still need to happen synchronously so zaw's autoloaded
# functions resolve when its source eventually runs
fpath=("${ZIM_HOME}/modules/zaw/functions" $fpath)
autoload -Uz filter-select fill-vars-or-accept
zsh-defer -a +1 +2 source "${ZIM_HOME}/modules/zaw/zaw.zsh"
# Bindings into zaw's filterselect keymap have to happen after the source above
zsh-defer -a +1 +2 bindkey -M filterselect '^r' down-line-or-history
zsh-defer -a +1 +2 bindkey -M filterselect '^j' down-line-or-history
zsh-defer -a +1 +2 bindkey -M filterselect '^k' up-line-or-history
# ^a accepts the highlighted entry into the buffer without running it
zsh-defer -a +1 +2 bindkey -M filterselect '^a' accept-search
zsh-defer -a +1 +2 bindkey -M filterselect '^t' accept-search

# }}}

# {{{ Including sources

include_source "opt.zsh" "opt.$OS.zsh"
include_source "zstyle.zsh" "zstyle.$OS.zsh"
include_source "bindkey.zsh" "bindkey.$OS.zsh"
include_source "prompt.zsh"
include_source "worktree-cd.zsh"

include_source "machine-based.zsh"
[ -f "$XDG_CONFIG_HOME/private/private.zsh" ] && source "$XDG_CONFIG_HOME/private/private.zsh"
include_source "alias.zsh" "alias.$OS.zsh"

# {{{ Including soft-based configurations

# herdr is a multiplexer itself, so its panes get a plain shell
is_command_present herdr && ! is_in_herdr && source "$ZDOTDIR/soft/multiplexer.zsh"
is_command_present jj && zsh-defer -a +1 +2 source_completion -a jj util completion zsh
is_command_present just && zsh-defer -a +1 +2 source_completion -a just --completions zsh
is_command_present kubectl && zsh-defer -a +1 +2 source_completion -a kubectl completion zsh
is_command_present gh && zsh-defer -a +1 +2 source_completion -a gh completion -s zsh
is_command_present openspec && zsh-defer -a +1 +2 source_completion -a openspec completion generate zsh
is_command_present herdr && zsh-defer -a +1 +2 source_completion -a herdr completion zsh
# source_completion caches any generated script, so the init costs no zoxide exec per shell
is_command_present zoxide && source_completion zoxide init zsh --cmd j
# deferred: its init runs `atuin uuid` and forks a search-index build
is_command_present atuin && zsh-defer -a +1 +2 source "$ZDOTDIR/soft/atuin.zsh"

# Load autosuggestions config
source "$ZDOTDIR/soft/autosuggestions.zsh"

# }}}

# }}}

# {{{ History configuration

export HISTFILE="$XDG_DATA_HOME/zsh_history"
export HISTSIZE=2147483647 # LONG_MAX
export SAVEHIST=$HISTSIZE

HISTORY_IGNORE='(ls|cd|cdu|pwd|history|clear|cls|exit)'

# }}}

# {{{ Other

source "$ZDOTDIR/python.zsh"

rationalize_path path

# gpg auto-starts its agent on demand; we only need GPG_TTY so pinentry can
# prompt on the right terminal.
export GPG_TTY=$TTY

# Proxy auto-enable - host detection and the reachability probe both run in the
# background so they never block ZLE (see proxy.zsh).
if (( $+functions[_proxy_auto_enable] )); then
  zsh-defer -a +1 +2 _proxy_auto_enable
fi

# }}}
