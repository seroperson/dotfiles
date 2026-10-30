#!/bin/zsh

# {{{ vi mode

bindkey -v
# reduce <esc> waiting
export KEYTIMEOUT=1

# }}}

# {{{ bind ^c to change mode to normal

bindkey -M viins '^c' vi-cmd-mode

# }}}

# {{{ do 'git status --short' when 'enter' was pressed in git repo

function do_enter() {
    if [ -n "$BUFFER" ]; then
        zle accept-line
        return 0
    fi
    echo
    if [ "$(git rev-parse --is-inside-work-tree 2> /dev/null)" = 'true' ]; then
        git st
    fi
    zle reset-prompt
    return 0
}
zle -N do_enter
bindkey '^m' do_enter

# }}}

# {{{ bind c-j to go to ..

function cd_up () {
    zle push-line
    LBUFFER='cd ..'
    zle accept-line
}

zle -N cd_up

bindkey '^j' cd_up

# }}}

# {{{ bind ^a to go to line start

# vi insert mode leaves ^a unbound (self-inserts the control char)
bindkey '^a' beginning-of-line

# }}}

# {{{ zaw configuration

bindkey '^g' zaw-git-recent-branches

# atuin-search comes from the deferred soft/atuin.zsh
is_command_present atuin && bindkey '^r' atuin-search || bindkey '^r' zaw-history
# `filterselect` keymap is created by zaw.zsh, which is defer-sourced from .zshrc;
# bindings into that keymap are also deferred from there

# }}}

# {{{ zsh-autosuggest

# Key bindings for accepting suggestions
bindkey '^ ' autosuggest-accept   # Ctrl+Space to accept full suggestion
bindkey '^w' forward-word         # Ctrl+w to accept one word

# }}}

# {{{ zsh-autocomplete

bindkey '^I' menu-select
bindkey "$terminfo[kcbt]" menu-select
bindkey -M menuselect '^I' menu-complete
bindkey -M menuselect "$terminfo[kcbt]" reverse-menu-complete

# }}}
