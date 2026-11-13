#!/usr/bin/env bash
# PreToolUse hook for Bash, Write and Edit; self-check: bash no-path-flake.sh --test
# a path-type flake copies its whole directory, ignored files and .git included, into the store on every change

set -euo pipefail

OPEN='getFlake[[:space:]]*\(?[[:space:]]*'
GETFLAKE_RE="${OPEN}(toString|\./|\.\./|/|~/|\"(path:|/|\./|\.\./|~|\\\$))"
CLI_RE="(^|[[:space:]\"'=])path:(\.|/|~|\\\$)"

REASON='Blocked: this loads a directory as a path-type flake, which copies the whole tree into the nix store - ignored files, worktrees, backups and .git included - on every content change. Use a git-tracked ref instead: `.` or `git+file://$PWD` on the command line, `--inputs-from .` to reuse the pinned nixpkgs, or `builtins.getFlake "git+file://${toString ./.}"` in an expression. To only borrow nixpkgs, read it from flake.lock: `builtins.fetchTree lock.nodes.${lock.nodes.root.inputs.nixpkgs}.locked`.'

decide() {
  local input path text
  input=$(cat)
  path=$(jq -r '.tool_input | .file_path // .notebook_path // .path // ""' <<<"$input")
  case "$path" in *.md | */no-path-flake.sh) return 0 ;; esac
  text=$(jq -r '.tool_input | [.command, .content, .new_source, .new_string, .newText,
      (.edits // [] | .[] | .new_string // .newText)] | map(select(type == "string")) | join("\n")' <<<"$input")
  [[ $text =~ $GETFLAKE_RE || $text =~ $CLI_RE ]] || return 0
  jq -n --arg reason "$REASON" '{hookSpecificOutput: {
      hookEventName: "PreToolUse",
      permissionDecision: "deny",
      permissionDecisionReason: $reason}}'
}

if [[ "${1:-}" == "--test" ]]; then
  fail=0
  check() { # name, tool_input json, expect-deny(0/1)
    out=$(jq -n --argjson ti "$2" '{tool_input: $ti}' | decide)
    got=$([[ "$out" == *'"deny"'* ]] && echo 1 || echo 0)
    if [[ "$got" == "$3" ]]; then echo "  ok   $1"; else echo "  FAIL $1 (expected deny=$3, got $got)"; fail=1; fi
  }
  cmd() { jq -n --arg c "$1" '{command: $c}'; }
  check "getFlake toString"      "$(cmd "nix shell --impure --expr 'let f = builtins.getFlake (toString ./.); in f'")" 1
  check "getFlake path literal"  "$(cmd "nix eval --impure --expr 'builtins.getFlake ./.'")"                    1
  check "getFlake path: string"  "$(cmd 'nix eval --impure --expr '\''builtins.getFlake "path:/home/x"'\''')"  1
  check "getFlake abs string"    "$(cmd 'nix eval --impure --expr '\''builtins.getFlake "/home/x"'\''')"       1
  check "getFlake interpolated"  "$(cmd 'nix eval --impure --expr '\''builtins.getFlake "${toString ./.}"'\''')" 1
  check "cli path:."             "$(cmd 'nix build path:.#web')"                                              1
  check "cli quoted path:\$PWD"  "$(cmd 'nix run "path:$PWD#test"')"                                          1
  check "override-input path:"   "$(cmd 'nix build --override-input dep path:/tmp/dep')"                      1
  check "heredoc script"         "$(cmd $'cat > t.sh <<EOF\nnix shell --impure --expr "builtins.getFlake (toString ./.)"\nEOF')" 1
  check "write sh"     '{"file_path":"/tmp/t.sh","content":"nix build path:./sub"}'                              1
  check "edit nix"     '{"file_path":"/x/f.nix","new_string":"f = builtins.getFlake (toString ./.);"}'           1
  check "pi edits"     '{"path":"/tmp/t.sh","edits":[{"oldText":"a","newText":"nix run path:.#x"}]}'           1
  check "getFlake git+file"      "$(cmd 'nix eval --impure --expr '\''builtins.getFlake "git+file://${toString ./.}"'\''')" 0
  check "getFlake github"        "$(cmd 'nix eval --impure --expr '\''builtins.getFlake "github:NixOS/nixpkgs/abc"'\''')"   0
  check "cli dot"                "$(cmd 'nix run .#test-extractors -- -q')"                                   0
  check "inputs-from"            "$(cmd 'nix shell --inputs-from . nixpkgs#redis')"                           0
  check "python annotation"      "$(cmd "rg -n 'def f(path: Path)' src")"                                     0
  check "yaml key"               "$(cmd $'printf "path: ./out\\n" > c.yml')"                                  0
  check "classpath"              "$(cmd 'java -Dspring.config=classpath:/app.yml -jar a.jar')"               0
  check "markdown exempt"        '{"file_path":"/x/CLAUDE.md","content":"never nix build path:."}'           0
  check "unrelated"              "$(cmd 'just test')"                                                         0
  out=$(jq -n '{tool_input: {}}' | decide)
  if [[ -z "$out" ]]; then echo "  ok   missing input allowed"
  else echo "  FAIL missing input (expected no output, got $out)"; fail=1; fi
  exit $fail
fi

input=$(cat)
# both patterns need one of these literals, so input without them skips the jq parse
[[ $input == *getFlake* || $input == *path:* ]] || exit 0
decide <<<"$input"
