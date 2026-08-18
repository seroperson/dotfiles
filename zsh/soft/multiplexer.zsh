#!/bin/zsh

# Autostart the multiplexer ($TERMINAL_MULTIPLEXER picks herdr or tmux)

if ! is_arg_present "$IS_PREVIEW" && ! is_in_tmux; then
    if [[ $TERM != "linux" ]]; then
        if [[ "$TERMINAL_MULTIPLEXER" == "herdr" ]]; then
            herdr
        elif is_command_present tmuxinator; then
            tmuxinator start empty
        else
            tmux -f $XDG_CONFIG_HOME/tmux/tmux.conf new-session -As main
        fi
    fi
else
    export TERM="screen-256color"
fi
