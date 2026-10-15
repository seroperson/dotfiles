#!/bin/zsh

# {{{ xdg

export XDG_CONFIG_HOME="$HOME/.config"
export XDG_CACHE_HOME="$HOME/.cache"
export XDG_DATA_HOME="$HOME/.local/share"

# managing zsh dot directory
export ZDOTDIR="$XDG_CONFIG_HOME/zsh"

# keep gnupg (config, keys, sockets) under XDG instead of ~/.gnupg
export GNUPGHOME="$XDG_CONFIG_HOME/gnupg"

# disposable tool state goes under ~/.cache, which the backup skips
export CHROME_CONFIG_HOME="$XDG_CACHE_HOME"

export PATH=$PATH:$HOME/.local/share/bin:$HOME/.local/bin:$HOME/.npm-global/bin:$HOME/.nix-profile/bin

# }}}

# {{{ language

export LANG=en_US.UTF-8

# Fixes weird WSL symbols
# https://github.com/microsoft/WSL/issues/4446
export LESSCHARSET="utf-8"


# }}}

# {{{ typeset
#     read more at:
#     * linux-mag.com/id/1079/
#     * zsh.sourceforge.net/Guide/zshguide03.html

# preserve just only unique path entries
typeset -U path

typeset -xTU SBT_OPTS sbt_opts " "
# an -Xmx here makes sbt skip its own memory defaults, -Xss4M among them
sbt_opts=("-Xmx4096M" "-Xss4M")

typeset -xTU _JAVA_OPTIONS java_opts " "
java_opts=("-XX:+DisableExplicitGC" \
    "-XX:+HeapDumpOnOutOfMemoryError" \
    "-ea")

# }}}

# {{{ identity

export EDITOR="nvim"
export VISUAL=$EDITOR
export PAGER="moor"
# no display under WSL, so URLs go to the Windows default browser
[ -n "$WSL_DISTRO_NAME" ] && export BROWSER="wsl-open"
export EMAIL="seroperson@gmail.com"

# }}}

# {{{ other

export NIX_CONFIG="extra-experimental-features = nix-command flakes"

# the systemd agent (services.ssh-agent in home.nix), the one the hermes gateway uses too
[ -S "$XDG_RUNTIME_DIR/ssh-agent" ] && export SSH_AUTH_SOCK="$XDG_RUNTIME_DIR/ssh-agent"

# don't create .lesshst
export LESSHISTFILE=-

# JDK17 sbt warning fix
export JDK_JAVA_OPTIONS="--add-opens=java.base/java.util=ALL-UNNAMED --add-opens=java.base/java.lang=ALL-UNNAMED --add-opens=jdk.compiler/com.sun.tools.javac.parser=ALL-UNNAMED --add-opens=jdk.compiler/com.sun.tools.javac.util=ALL-UNNAMED --add-opens=jdk.compiler/com.sun.tools.javac.file=ALL-UNNAMED --add-opens=jdk.compiler/com.sun.tools.javac.tree=ALL-UNNAMED --add-opens=jdk.compiler/com.sun.tools.javac.api=ALL-UNNAMED"

# 'ls' coloring
export LS_COLORS="di=34;40:ln=35;40:so=32;40:pi=33;40:"

# Claude Code tool commands yield the CPU to terminals; WSL keeps both in one
# cgroup, so nice is what ranks them (pi/bash-env does the same for pi)
[ -n "$CLAUDECODE" ] && renice -n 10 -p $$ >/dev/null 2>&1

# }}}

# {{{ machine-based

[ -f "$ZDOTDIR/machine-based.zshenv" ] && source "$ZDOTDIR/machine-based.zshenv"

# claudish-to-english talks to DeepSeek through its Anthropic-compatible
# endpoint, but only reads CLAUDISH_ANTHROPIC_KEY / ANTHROPIC_API_KEY
[ -n "$DEEPSEEK_API_KEY" ] && export CLAUDISH_ANTHROPIC_KEY="$DEEPSEEK_API_KEY"

# }}}

# {{{ proxy

if [ -f "$XDG_CONFIG_HOME/proxy/proxy.zsh" ]; then
  source "$XDG_CONFIG_HOME/proxy/proxy.zsh"
fi

# }}}
