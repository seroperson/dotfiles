#!/bin/zsh

alias -g G='|grep'
alias -g L='|less'

alias less="moor"

# {{{ 'ls' aliases

alias l='ls'

if is_command_present eza; then
    # eza.rocks
    # eza 0.23+ reads piped stdin as the path list when no args are given
    # (eza-community/eza#1568), so bare `ls` under a non-tty stdin prints
    # nothing - default the operand to the cwd ourselves
    ls() {
        (($# == 0)) && set -- .
        command eza -lh --all --group-directories-first --sort=mod --time-style=long-iso --icons=always "$@"
    }
else
    alias ls='ls -Failh'
fi

# }}}

# {{{ 'cd' aliases

alias .='ls'
alias ..='cd ..'
alias ...='cd ../..'
alias cd..='..'
alias cdu='cd-gitroot'

# }}}

# {{{ aliases just with additional parameters

alias mkdir='mkdir -pv'
alias grep='grep -Eai --color=auto'
[[ $OS == lin ]] && alias dmesg='dmesg -L'
alias ping='ping -c 4 -v'
alias df='df -h'
alias du='du -ch'
export MOOR='--statusbar=bold --no-linenumbers --mousemode scroll'

# }}}

# {{{ just abbrevations

if is_command_present nvim; then
    alias vim='nvim'
fi

alias rmd='rm -rf'
alias g='git'

# }}}

# {{{ k8s

# The apiserver is only reachable through a tunnel, in one of two shapes:
#   1. kubevpn running locally  -> a utun* iface + its own temp kubeconfig.
#   2. kubevpn running elsewhere (e.g. the Windows host) -> an SSH port-forward,
#      opened on demand below, exposes the apiserver on 127.0.0.1:$KUBEVPN_FWD_PORT.
#      Connection details come from KUBEVPN_SSH_* in machine-based.zshenv.
# Keep ~/.kube/kubevpn.yaml pointed at whichever is live so scripts that inherit
# $KUBECONFIG but never source these aliases reach the cluster too; cleared when
# nothing is up. The default kubeconfig itself targets a firewalled apiserver.
KUBEVPN_KUBECONFIG="$HOME/.kube/kubevpn.yaml"
KUBEVPN_FWD_PORT="${KUBEVPN_FWD_PORT:-6443}"

# Is the apiserver reachable on the local forward port?
_kubevpn_tunnel_up() { ss -Hltn 2>/dev/null | grep -q "127.0.0.1:${KUBEVPN_FWD_PORT}\b"; }

# Case 2: open the SSH port-forward on demand, detached, if configured
# (KUBEVPN_SSH_TARGET) and not already up. No-op on machines without it.
_kubevpn_ensure_tunnel() {
    [[ -n "$KUBEVPN_SSH_TARGET" ]] || return 1
    _kubevpn_tunnel_up && return 0
    local -a opts
    opts=(-N -L "127.0.0.1:${KUBEVPN_FWD_PORT}:127.0.0.1:${KUBEVPN_FWD_PORT}"
          -o ServerAliveInterval=15 -o ServerAliveCountMax=3
          -o ExitOnForwardFailure=yes -o StrictHostKeyChecking=accept-new -o BatchMode=yes)
    [[ -n "$KUBEVPN_SSH_PROXY" ]] && opts+=(-o "ProxyCommand=${KUBEVPN_SSH_PROXY}")
    [[ -n "$KUBEVPN_SSH_KEY" ]]   && opts+=(-i "$KUBEVPN_SSH_KEY")
    setsid -f ssh "${opts[@]}" "$KUBEVPN_SSH_TARGET" </dev/null >/dev/null 2>&1
    local i
    for i in {1..24}; do _kubevpn_tunnel_up && return 0; sleep 0.25; done
    return 1
}

_kubevpn_sync_kubeconfig() {
    # 1. Local kubevpn: symlink its newest temp kubeconfig.
    local kc=(~/.kubevpn/temp/*_k3s.yaml_*(Nom.))
    if (( $#kc )) && ip -o link show 2>/dev/null | grep -q 'utun[0-9]'; then
        ln -sfn "$kc[1]" "$KUBEVPN_KUBECONFIG"
        return
    fi
    # 2. SSH-forwarded apiserver on localhost: derive a kubeconfig from the default
    #    one, retargeted at the forward, keeping the real host as TLS SNI so the
    #    cluster cert still verifies.
    local cfg="$HOME/.kube/config"
    if [[ -f "$cfg" ]] && _kubevpn_tunnel_up; then
        local sni="${KUBEVPN_APISERVER_SNI:-$(sed -nE 's#[[:space:]]*server:[[:space:]]*https?://([^:/[:space:]]+).*#\1#p' "$cfg" | head -1)}"
        sed -E "s#server:[[:space:]]*https?://[^[:space:]]+#server: https://127.0.0.1:${KUBEVPN_FWD_PORT}#" "$cfg" > "$KUBEVPN_KUBECONFIG"
        if [[ -n "$sni" ]] && ! grep -q 'tls-server-name:' "$KUBEVPN_KUBECONFIG"; then
            sed -i -E "s#(server: https://127\.0\.0\.1:${KUBEVPN_FWD_PORT})#\1\n    tls-server-name: ${sni}#" "$KUBEVPN_KUBECONFIG"
        fi
        chmod 600 "$KUBEVPN_KUBECONFIG"
        return
    fi
    # Nothing up.
    rm -f "$KUBEVPN_KUBECONFIG"
}

if is_command_present kubevpn; then
    # Refresh the symlink after connect/disconnect and point the current shell
    # (and scripts it spawns) at it, unless KUBECONFIG was set to something else.
    kubevpn() {
        command kubevpn "$@"
        local rc=$?
        _kubevpn_sync_kubeconfig
        if [[ -e "$KUBEVPN_KUBECONFIG" && ( -z "$KUBECONFIG" || "$KUBECONFIG" == "$KUBEVPN_KUBECONFIG" ) ]]; then
            export KUBECONFIG="$KUBEVPN_KUBECONFIG"
        elif [[ ! -e "$KUBEVPN_KUBECONFIG" && "$KUBECONFIG" == "$KUBEVPN_KUBECONFIG" ]]; then
            unset KUBECONFIG
        fi
        return $rc
    }
fi

if is_command_present kubectl; then
    # Interactive fallback: when KUBECONFIG is unset or points at the (possibly
    # stale/missing) tunnel config, refresh it and use it if a tunnel is live.
    kubectl() {
        if [[ -z "$KUBECONFIG" || "$KUBECONFIG" == "$KUBEVPN_KUBECONFIG" ]]; then
            _kubevpn_ensure_tunnel
            _kubevpn_sync_kubeconfig
            if [[ -e "$KUBEVPN_KUBECONFIG" ]]; then
                KUBECONFIG="$KUBEVPN_KUBECONFIG" command kubectl "$@"
                return
            fi
        fi
        command kubectl "$@"
    }
    alias k='kubectl'
fi

# }}}

# Pinned default model. The [1m] suffix is REQUIRED, not cosmetic: it is what
# makes Claude Code request the context-1m-2025-08-07 beta (the binary maps that
# beta to "long_context" and parses the suffix). Without it the window falls back
# to 200k, and sessions carrying 800k+ of history read as 0% and auto-compact on
# every startup. Cost of the suffix: it changes the model's cache key, so the
# first resume of a big session re-reads its history uncached and is slow - that
# is a one-time rebuild per session, not a recurring cost
claudex() {
    emulate -L zsh
    local mode=""
    local -a args
    for arg in "$@"; do
        case $arg in
        --ds) mode=ds ;;
        --z) mode=z ;;
        *) args+=("$arg") ;;
        esac
    done
    case $mode in
    ds)
        ANTHROPIC_BASE_URL="https://api.deepseek.com/anthropic" \
        ANTHROPIC_AUTH_TOKEN="$DEEPSEEK_API_KEY" \
        ENABLE_PROMPT_CACHING_1H="1" \
        ANTHROPIC_MODEL="deepseek-v4-pro" \
        ANTHROPIC_DEFAULT_OPUS_MODEL="deepseek-v4-pro" \
        ANTHROPIC_DEFAULT_SONNET_MODEL="deepseek-v4-flash" \
        ANTHROPIC_DEFAULT_HAIKU_MODEL="deepseek-v4-flash" \
            claude --settings '{"env":{"CLAUDE_CODE_MAX_CONTEXT_TOKENS":"1000000","CLAUDE_CODE_SUBAGENT_MODEL":"deepseek-v4-flash"}}' \
                   --dangerously-skip-permissions "${args[@]}"
        ;;
    z)
        ANTHROPIC_BASE_URL="https://api.z.ai/api/anthropic" \
        ANTHROPIC_AUTH_TOKEN="$ZAI_API_KEY" \
        API_TIMEOUT_MS="3000000" \
        ENABLE_PROMPT_CACHING_1H="1" \
        ANTHROPIC_MODEL="glm-5.4[1m]" \
        ANTHROPIC_DEFAULT_OPUS_MODEL="glm-5.4[1m]" \
        ANTHROPIC_DEFAULT_SONNET_MODEL="glm-4.7" \
        ANTHROPIC_DEFAULT_HAIKU_MODEL="glm-4.7" \
            claude --settings '{"env":{"CLAUDE_CODE_MAX_CONTEXT_TOKENS":"1000000","CLAUDE_CODE_SUBAGENT_MODEL":"glm-4.7"}}' \
                   --dangerously-skip-permissions "${args[@]}"
        ;;
    *)
        ANTHROPIC_MODEL="sonnet[1m]" \
            claude --settings '{"env":{"CLAUDE_CODE_MAX_CONTEXT_TOKENS":"1000000","CLAUDE_CODE_SUBAGENT_MODEL":"claude-sonnet-5"}}' \
                   --dangerously-skip-permissions "${args[@]}"
        ;;
    esac
}

# claudex for browser work: the shared MCP file (chrome-devtools plus
# vibe-annotations) and the screenshot/zoom block lifted - two gates come
# down: the PreToolUse hook reads the env var and the CLAUDE.md rule is
# overridden in the system prompt because a static file cannot see the env
claude-browser() {
    emulate -L zsh
    local mcp_config="$HOME/.dotfiles/claude/mcp-browser.json"
    local bladebro=0
    local -a args
    while (( $# )); do
        case $1 in
        --) break ;;
        --bladebro) bladebro=1 ;;
        *) args+=("$1") ;;
        esac
        shift
    done
    if (( ! bladebro )); then
        mcp_config=$(jq -c 'del(.mcpServers.bladebro)' "$mcp_config") || return
    fi
    CLAUDE_ALLOW_BROWSER_SCREENSHOT=1 claudex \
        --mcp-config "$mcp_config" \
        --append-system-prompt 'Browser screenshots are enabled for this session: the `computer` screenshot and zoom actions are allowed, overriding the CLAUDE.md rule against them. They still cost ~15k tokens each and are re-read every later turn, so read pages with get_page_text/read_page/find and reach for an image only when the task needs the picture itself.' \
        "${args[@]}" "$@"
}

# Same launch shape as claudex, only the models differ (main + subagent), so
# cache survives a resume across the two - the [1m] window applies to 4.6 too
claudex46() {
    ANTHROPIC_MODEL="claude-sonnet-4-6[1m]" \
        claude --settings '{"env":{"CLAUDE_CODE_MAX_CONTEXT_TOKENS":"1000000","CLAUDE_CODE_SUBAGENT_MODEL":"claude-sonnet-4-6[1m]"}}' \
               --dangerously-skip-permissions "$@"
}

# zcode emits no hook until its first prompt is submitted - SessionStart
# included - so its herdr integration cannot claim the pane when the TUI opens
# and the agents list stays empty until you type something. Claim it here and
# release it on exit, so a closed session does not linger in the list.
# Management subcommands (skills, plugins, doctor, ...) are left alone: only a
# bare invocation or one that starts with a flag opens the TUI
zcode() {
    if [ $# -gt 0 ] && [ "${1#-}" = "$1" ]; then
        command zcode "$@"
        return
    fi
    "$HOME/.zcode/hooks/herdr.sh" --claim
    # so the sidebar shows the plan windows from the start, not just after the
    # first turn refreshes them
    (setsid "$HOME/.zcode/hooks/herdr.sh" --quota >/dev/null 2>&1 &) 2>/dev/null
    # No PI_HARDWARE_CURSOR=1 here: it does show the real caret, but pi-tui
    # re-decides every frame - positionHardwareCursor hides it whenever a
    # render carries no cursor marker, and the Editor only emits one while it
    # holds focus - so the caret blinks in and out. The drawn reverse-video
    # block is at least stable
    command zcode "$@"
    local rc=$?
    "$HOME/.zcode/hooks/herdr.sh" --release
    return $rc
}

# OpenCode Go re-serves glm and deepseek ids, so the provider is always pinned
_opencode_go_pick() {
    fzf --header-lines=1 --with-nth=2.. --prompt='opencode-go> ' | awk '{print $2}'
}

_omp_go_pick() {
    command omp models opencode-go --json --no-extensions |
        jq -r '["provider", "model", "context"], (.models[] | [.provider, .id, "\(.contextWindow / 1000 | floor)k"]) | @tsv' |
        column -t -s $'\t' | _opencode_go_pick
}

_oc_go_pick() {
    { print 'provider model'; command opencode models --standalone | awk -F/ '$1 == "opencode-go" { print $1, $2 }' } |
        column -t | _opencode_go_pick
}

omp() {
    emulate -L zsh
    if (( ! ${argv[(I)--go|--go=*|--ds|--z]} )); then
        command omp "$@"
        return
    fi
    local -a args
    local go=0 go_model="" preset_model="" preset_model_go="" has_model=0
    while (( $# )); do
        case $1 in
        --ds) preset_model="deepseek/deepseek-v4-pro" ;;
        --z)
            preset_model="zai/glm-5.4:high"
            # Go does not serve glm-5.4 yet
            preset_model_go="glm-5.3-flash:high"
            ;;
        --go=*)
            go=1
            go_model=${1#--go=}
            ;;
        --go)
            go=1
            if (( $# >= 2 )) && [[ $2 != -* && $2 != *" "* && $2 != *.jsonl ]]; then
                go_model=$2
                shift
            fi
            ;;
        --model)
            has_model=1
            if (( $# >= 2 )); then
                args+=(--model "$2")
                shift
            else
                args+=("$1")
            fi
            ;;
        *) args+=("$1") ;;
        esac
        shift
    done
    if (( go )); then
        if [[ -n $go_model ]]; then
            args+=(--model "opencode-go/${go_model#opencode-go/}")
        elif [[ -n $preset_model ]]; then
            args+=(--model "opencode-go/${preset_model_go:-${preset_model#*/}}")
        elif (( has_model )); then
            local i=${args[(i)--model]}
            (( i < $#args )) && args[$((i + 1))]="opencode-go/${args[$((i + 1))]#*/}"
        else
            go_model=$(_omp_go_pick)
            [[ -n $go_model ]] || return 1
            args+=(--model "opencode-go/$go_model")
        fi
    elif [[ -n $preset_model ]] && (( ! has_model )); then
        args+=(--model "$preset_model")
    fi
    command omp "${args[@]}"
}

opencode() {
    emulate -L zsh
    if (( ! ${argv[(I)--go|--go=*|--ds|--z]} )); then
        command opencode "$@"
        return
    fi
    local -a args
    local go=0 go_model="" preset_model="" preset_model_go=""
    while (( $# )); do
        case $1 in
        --ds) preset_model="deepseek/deepseek-v4-pro" ;;
        --z)
            preset_model="zai-coding-plan/glm-5.4"
            # Go does not serve glm-5.4 yet
            preset_model_go="glm-5.3-flash"
            ;;
        --go=*)
            go=1
            go_model=${1#--go=}
            ;;
        --go)
            go=1
            if (( $# >= 2 )) && [[ $2 != -* && $2 != *" "* && $2 != *.jsonl && $2 != ses_* ]]; then
                go_model=$2
                shift
            fi
            ;;
        *) args+=("$1") ;;
        esac
        shift
    done
    local target=""
    if (( go )); then
        if [[ -n $go_model ]]; then
            target="opencode-go/${go_model#opencode-go/}"
        elif [[ -n $preset_model ]]; then
            target="opencode-go/${preset_model_go:-${preset_model#*/}}"
        elif [[ ${OPENCODE_CONFIG_CONTENT:-} == *'"model":"'* ]]; then
            go_model=${${OPENCODE_CONFIG_CONTENT#*\"model\":\"}%%\"*}
            target="opencode-go/${go_model#*/}"
        else
            go_model=$(_oc_go_pick)
            [[ -n $go_model ]] || return 1
            target="opencode-go/$go_model"
        fi
    else
        target=$preset_model
    fi
    OPENCODE_CONFIG_CONTENT="{\"model\":\"$target\"}" command opencode "${args[@]}"
}

# the bare OpenCode TUI has no --model flag; the private server the wrapper starts reads this inline config instead
_opencode_model() {
    OPENCODE_CONFIG_CONTENT="{\"model\":\"$1\"}" opencode "${@:2}"
}

# Zen's free models answer only OpenCode's own client, which is why they live here and not in pi or omp
typeset -g _opencode_zen_model=glm-5.3-flash-free
oczen() {
    local model=$_opencode_zen_model
    if [[ -n $1 && $1 != -* ]]; then
        model=$1
        shift
    fi
    _opencode_model "opencode/$model" "$@"
}

# Codex lookup is opt-in: claudecr, picr and ompcr convert rollouts, codexcr hands ids to codex itself
_session_resolve() {
	emulate -L zsh
	local arg=$1 f codex_sessions="${CODEX_HOME:-$HOME/.codex}/sessions"
	if [[ $arg == *.jsonl ]]; then
		f=${~arg}
		[[ -f $f ]] || { print -u2 "session file not found: $arg"; return 1 }
	else
		local -a matches
		matches=(
			~/.omp/agent/sessions/*/*_${arg}*.jsonl(N)
			~/.pi/agent/sessions/*/*_${arg}*.jsonl(N)
			~/.claude/projects/*/${arg}*.jsonl(N)
		)
		if [[ ${2:-} == codex ]]; then
			for f in "$codex_sessions"/*/*/*/rollout-*.jsonl(N); do
				[[ ${${f:t:r}[-36,-1]} == "$arg"* ]] && matches+=( "$f" )
			done
		fi
		(( $#matches )) || { print -u2 "no session matches $arg"; return 1 }
		f=$(command ls -t -- "${matches[@]}" | head -1)
	fi
	case $f:h/ in
		$HOME/.omp/agent/sessions/*)	print omp:$f ;;
		$HOME/.pi/agent/sessions/*)	print pi:$f ;;
		$HOME/.claude/projects/*)	print claude:$f ;;
		"$codex_sessions"/*)
			[[ ${2:-} == codex ]] || { print -u2 "Codex import is only supported by claudecr, picr and ompcr"; return 1 }
			print -r -- "codex:$f" ;;
		*)	print -u2 "cannot tell which agent owns $f"; return 1 ;;
	esac
}

# headless claude -> pi import dance; prints the fresh pi session file
_pi_import_claude() {
	emulate -L zsh
	local ext="$HOME/.pi/agent/extensions/import-claude-resume.ts"
	local -a before after fresh
	before=( ~/.pi/agent/sessions/*/*.jsonl(N) )
	pi -p --no-session --no-extensions -e "$ext" "/import-claude-resume $1" >/dev/null
	after=( ~/.pi/agent/sessions/*/*.jsonl(N) )
	# unquoted: quoted makes :| scalar and drops the exclusion, joining all paths into one word
	fresh=( ${after:|before} )
	(( $#fresh )) || {
		print -u2 "import produced no pi session (bad id or no importable turns)"
		return 1
	}
	command ls -t -- "${fresh[@]}" | head -1
}

# Continue any omp, pi, claude or codex session in pi. omp files are pi-format
# plus leading title records pi's loader rejects, so they resume from a
# stripped copy under ~/.pi/agent/sessions; claude needs the headless import
# dance; a codex rollout first converts to a throwaway claude session, then
# takes the same dance. Extra args become the first prompt
picr() {
	emulate -L zsh
	local -a mode_args
	while [[ ${1:-} == (--ds|--z|--go*) ]]; do
		mode_args+=("$1")
		local flag=$1
		shift
		if [[ $flag == --go && -n ${1:-} && $1 != -* && $1 != *.jsonl ]] && (( $# >= 2 )); then
			mode_args+=("$1")
			shift
		fi
	done
	(( $# )) || { print -u2 "usage: picr [--ds|--z|--go [model]] <session id, prefix or .jsonl path>"; return 1 }
	local resolved
	resolved=$(_session_resolve "$1" codex) || return
	local kind=${resolved%%:*} src=${resolved#*:}
	shift
	case $kind in
	pi)
		pi "${mode_args[@]}" --session "$src" "$@" ;;
	omp)
		local dst="$HOME/.pi/agent/sessions/${src:h:t}/${src:t}"
		if [[ ! -f $dst ]]; then
			mkdir -p "${dst:h}"
			grep -v '^{"type":"title"' "$src" > "$dst"
		fi
		pi "${mode_args[@]}" --session "$dst" "$@" ;;
	claude)
		local dst
		dst=$(_pi_import_claude "$src") || return
		pi "${mode_args[@]}" --session "$dst" "$@" ;;
	codex)
		local hop dst
		hop=$(python3 "$HOME/.claude/import-pi-session.py" "$src") || return
		# the path mirrors write_claude's re.sub(r"[^a-zA-Z0-9]", "-", cwd) project dir munging
		hop="$HOME/.claude/projects/${PWD//[^a-zA-Z0-9]/-}/${hop}.jsonl"
		dst=$(_pi_import_claude "$hop")
		rm -f -- "$hop"
		rmdir -- "${hop:h}" 2>/dev/null
		[[ -n $dst ]] || return 1
		pi "${mode_args[@]}" --session "$dst" "$@" ;;
	esac
}

# omp's store path for a pi session file: omp renames pi-style --<abs path>-- folders on sight
_omp_session_path() {
	emulate -L zsh
	local d=${1:h:t} h=--${${HOME#/}//\//-}
	case $d in
	$h--) d=- ;;
	$h-*--) d=-${${d#$h-}%--} ;;
	--tmp--) d=-tmp ;;
	--tmp-*--) d=${${d#-}%--} ;;
	esac
	print -r -- $HOME/.omp/agent/sessions/$d/${1:t}
}

# Continue any omp, pi, claude or codex session in omp. omp resumes natively; a
# pi session resumes from a copy in omp's store, since omp rewrites the store a
# resumed file sits in (folder renames under running pi, title records pi
# rejects). claude and codex import through pi (omp's own --from-claude is a
# picker with no CLI selector, codex converts to claude first) and land as an
# omp-session copy. No args: omp's resume picker. Extra args become the first
# prompt
ompcr() {
	emulate -L zsh
	local -a mode_args
	while [[ ${1:-} == (--ds|--z|--go*) ]]; do
		mode_args+=("$1")
		local flag=$1
		shift
		if [[ $flag == --go && -n ${1:-} && $1 != -* && $1 != *.jsonl ]] && ( (( $# >= 2 )) || ! _session_resolve "$1" >/dev/null 2>&1 ); then
			mode_args+=("$1")
			shift
		fi
	done
	if (( $# == 0 )); then
		omp "${mode_args[@]}" -r
		return
	fi
	local resolved
	resolved=$(_session_resolve "$1" codex) || return
	local kind=${resolved%%:*} src=${resolved#*:}
	shift
	case $kind in
	omp)
		omp "${mode_args[@]}" --resume "$src" "$@" ;;
	pi)
		local dst=$(_omp_session_path "$src")
		if [[ ! -f $dst ]]; then
			mkdir -p "${dst:h}"
			cp "$src" "$dst"
		fi
		omp "${mode_args[@]}" --resume "$dst" "$@" ;;
	claude)
		local imported dst
		imported=$(_pi_import_claude "$src") || return
		dst=$(_omp_session_path "$imported")
		mkdir -p "${dst:h}"
		cp "$imported" "$dst"
		omp "${mode_args[@]}" --resume "$dst" "$@" ;;
	codex)
		local hop imported dst
		hop=$(python3 "$HOME/.claude/import-pi-session.py" "$src") || return
		# the path mirrors write_claude's re.sub(r"[^a-zA-Z0-9]", "-", cwd) project dir munging
		hop="$HOME/.claude/projects/${PWD//[^a-zA-Z0-9]/-}/${hop}.jsonl"
		imported=$(_pi_import_claude "$hop")
		rm -f -- "$hop"
		rmdir -- "${hop:h}" 2>/dev/null
		[[ -n $imported ]] || return 1
		dst=$(_omp_session_path "$imported")
		mkdir -p "${dst:h}"
		cp "$imported" "$dst"
		omp "${mode_args[@]}" --resume "$dst" "$@" ;;
	esac
}

claudecr() {
	emulate -L zsh
	local -a mode_args
	while [[ ${1:-} == (--ds|--z) ]]; do
		mode_args+=("$1")
		shift
	done
	if (( $# == 0 )); then
		claudex "${mode_args[@]}" --resume
		return
	fi
	local resolved
	resolved=$(_session_resolve "$1" codex) || return
	local kind=${resolved%%:*} src=${resolved#*:}
	shift
	case $kind in
	claude)
		claudex "${mode_args[@]}" --resume "${src:t:r}" "$@" ;;
	pi|omp|codex)
		local id
		id=$(python3 "$HOME/.claude/import-pi-session.py" "$src" "$@") || return
		claudex "${mode_args[@]}" --resume "$id" ;;
	esac
}

if is_command_present bat; then
    alias cat="bat --decorations never"
fi

# codex's native resume picker, or a specific session id passed through;
# a claude session id imports into codex's store first (dialogue text only)
codexcr() {
	emulate -L zsh
	if (( $# == 0 )); then
		codex resume
		return
	fi
	local resolved
	if resolved=$(_session_resolve "$1" 2>/dev/null) && [[ ${resolved%%:*} == claude ]]; then
		local src=${resolved#*:} id
		shift
		id=$(python3 "$HOME/.claude/import-claude-codex.py" "$src") || return
		codex resume "$id" "$@"
	else
		codex resume "$@"
	fi
}

# OpenCode keeps sessions in sqlite, so a pi or omp session imports as a new one, dialogue only like claudecr
occr() {
	emulate -L zsh
	local provider model
	if [[ ${1:-} == --zen ]]; then
		provider=opencode
		model=$_opencode_zen_model
		shift
	elif [[ ${1:-} == --ds ]]; then
		provider=deepseek
		model=deepseek-v4-pro
		shift
	elif [[ ${1:-} == --z ]]; then
		provider=zai-coding-plan
		model=glm-5.4
		shift
	elif [[ ${1:-} == --go* ]]; then
		provider=opencode-go
		if [[ $1 == --go=* ]]; then
			model=${1#--go=}
			shift
		else
			shift
			if [[ -n ${1:-} && $1 != -* && $1 != ses_* && $1 != *.jsonl ]] && ! _session_resolve "$1" >/dev/null 2>&1; then
				model=$1
				shift
			else
				model=$(_oc_go_pick)
				[[ -n $model ]] || return 1
			fi
		fi
		model=${model#opencode-go/}
	elif (( $# == 0 )); then
		opencode --continue
		return
	fi
	local id=${1:-}
	if [[ -z $id ]]; then
		id=$(command opencode session list --standalone --format json -n 1 | jq -r '.[0].id // empty')
		[[ -n $id ]] || { print -u2 "occr: no OpenCode session to continue here"; return 1 }
	fi
	if [[ $id == ses_* ]]; then
		# a model pinned on the session outranks the configured default, so --zen and --go pin it there
		if [[ -n $model ]]; then
			command opencode api --standalone POST "/api/session/$id/model" -d "{\"model\":{\"providerID\":\"$provider\",\"id\":\"$model\"}}" >/dev/null || return
		fi
	else
		local resolved session
		resolved=$(_session_resolve "$id") || return
		[[ $resolved == (pi|omp):* ]] || { print -u2 "occr: only OpenCode, pi and omp sessions continue in OpenCode"; return 1 }
		session=$(python3 "$HOME/.claude/import-pi-session.py" --to opencode ${model:+--model=$provider/$model} "${resolved#*:}") || return
		id=$(print -r -- "$session" | command opencode session import --standalone /dev/stdin) || return
		id=${id##* }
	fi
	local -a initial
	(( $# > 1 )) && initial=(--prompt "${*:2}")
	command opencode --session "$id" "${initial[@]}"
}

# Browser MCPs (chrome-devtools, vibe-annotations) are opt-in: they cost
# tool-schema tokens in every session, so plain claude/pi/omp start without
# them and these variants add them for that session only (claude-browser
# above is the claudex-based variant)
alias pi-browser='BROWSER_MCP=1 pi'
alias omp-browser='BROWSER_MCP=1 omp'
alias codex-browser='codex --profile browser'
alias opencode-browser='BROWSER_MCP=1 opencode'

# {{{ common typos

alias :q='exit'

# }}}
