#!/usr/bin/env bats
# Tests for bin/ct against recorded tmux invocations. The stubs prepend PATH;
# ct never executes `claude` itself, so asserting the tmux argv is the truth.

setup() {
  REPO="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
  export PATH="$REPO/tests/stubs:$PATH"
  export TMUX_STUB_LOG="$BATS_TEST_TMPDIR/tmux.log"
  export TMUX_STUB_SESSIONS="$BATS_TEST_TMPDIR/sessions"
  # Not the caller's ct settings: an agent started by ct-autostart has some set.
  # Nor its XDG_CONFIG_HOME: GitHub's runners set one, and ct reads wake.md from
  # it rather than from the test's $HOME.
  unset XDG_CONFIG_HOME CT_NO_REPO_SKILLS CT_KEEP_MODEL CT_AUTOSTART_GLOB CT_WORKSPACE_ROOT CT_FRESH CT_DETACH CT_AGENT CT_WAKE CT_WAKE_SINCE CT_WAKE_FILE CT_OPENCODE_WEB CT_OPENCODE_SERVER_PORT CT_OPENCODE_SERVER_WAIT CT_PROFILE CURL_STUB_FAIL CURL_STUB_HEALTH_FAILS CURL_STUB_SESSIONS DIRENV_STUB_BLOCKED
  export DIRENV_STUB_LOG="$BATS_TEST_TMPDIR/direnv.log"
  : > "$TMUX_STUB_LOG"; : > "$TMUX_STUB_SESSIONS"
  export HOME="$BATS_TEST_TMPDIR/home"
  mkdir -p "$HOME/dev/agent-alpha/repo-x" "$HOME/dev/agent-alpha-2" "$HOME/elsewhere"
  unset CT_DETACH CT_WORKSPACE_ROOT || true
  export CT_DETACH=1   # tests are non-TTY; assert creation, not attach
}

run_ct() { ( cd "$1" && shift && run_from="$PWD" "$REPO/bin/ct" "$@" ); }

@test "session named after the workspace, not the inner repo dir" {
  ( cd "$HOME/dev/agent-alpha/repo-x" && "$REPO/bin/ct" )
  grep -q -- '-s claude-agent-alpha ' "$TMUX_STUB_LOG"
  ! grep -q -- 'claude-repo-x' "$TMUX_STUB_LOG"
}

@test "claude starts at the workspace root even when ct runs inside a repo" {
  ( cd "$HOME/dev/agent-alpha/repo-x" && "$REPO/bin/ct" )
  # one start dir means one transcript key for the agent, whichever clone ct ran in
  grep -q -- "-c $HOME/dev/agent-alpha " "$TMUX_STUB_LOG"
  ! grep -q -- "-c $HOME/dev/agent-alpha/repo-x " "$TMUX_STUB_LOG"
}

@test "claude gets --name <workspace> when caller passed no -n" {
  ( cd "$HOME/dev/agent-alpha" && "$REPO/bin/ct" )
  grep -q -- '--name agent-alpha' "$TMUX_STUB_LOG"
}

@test "caller's -n wins over the derived name" {
  ( cd "$HOME/dev/agent-alpha" && "$REPO/bin/ct" -n custom )
  ! grep -q -- '--name agent-alpha' "$TMUX_STUB_LOG"
  grep -q -- '-n custom' "$TMUX_STUB_LOG"
}

@test "CT_WORKSPACE_ROOT overrides the default roots" {
  mkdir -p "$HOME/elsewhere/ws1/inner"
  ( cd "$HOME/elsewhere/ws1/inner" && CT_WORKSPACE_ROOT="$HOME/elsewhere" "$REPO/bin/ct" )
  grep -q -- '-s claude-ws1 ' "$TMUX_STUB_LOG"
}

@test "outside all roots falls back to the current directory name" {
  ( cd "$HOME/elsewhere" && "$REPO/bin/ct" )
  grep -q -- '-s claude-elsewhere ' "$TMUX_STUB_LOG"
}

@test "no trailing dash in sanitized names" {
  mkdir -p "$HOME/dev/agent-b"
  ( cd "$HOME/dev/agent-b" && "$REPO/bin/ct" )
  ! grep -qE -- '-s claude-[A-Za-z0-9_-]*- ' "$TMUX_STUB_LOG"
}

@test "has-session probes use exact-match = prefix" {
  ( cd "$HOME/dev/agent-alpha" && "$REPO/bin/ct" )
  grep -q -- 'has-session -t =claude-agent-alpha' "$TMUX_STUB_LOG"
}

@test "refuses to attach when @ct_workspace names another workspace" {
  echo "claude-agent-alpha" > "$TMUX_STUB_SESSIONS"
  export TMUX_STUB_WS="$HOME/dev/agent-OTHER"
  run bash -c "cd '$HOME/dev/agent-alpha' && '$REPO/bin/ct'"
  [ "$status" -eq 1 ]
  [[ "$output" == *"refusing to attach"* ]]
}

@test "running session + CT_DETACH exits 0 without attaching, args warned as ignored" {
  echo "claude-agent-alpha" > "$TMUX_STUB_SESSIONS"
  export TMUX_STUB_WS="$HOME/dev/agent-alpha"
  run bash -c "cd '$HOME/dev/agent-alpha' && '$REPO/bin/ct' --continue"
  [ "$status" -eq 0 ]
  [[ "$output" == *"already running"* ]]
  ! grep -q -- 'new-session' "$TMUX_STUB_LOG"
}

@test "arguments with spaces survive quoting into the tmux command" {
  ( cd "$HOME/dev/agent-alpha" && "$REPO/bin/ct" -p 'two words' )
  grep -qE -- "two\\\\? words" "$TMUX_STUB_LOG"
}

@test "legacy trailing-dash session gets adopted" {
  echo "claude-agent-alpha-" > "$TMUX_STUB_SESSIONS"
  run bash -c "cd '$HOME/dev/agent-alpha' && '$REPO/bin/ct'"
  grep -q -- 'rename-session -t =claude-agent-alpha- claude-agent-alpha' "$TMUX_STUB_LOG"
}

# --- auto-resume (2026-09-11 regression: a dead session must not come back empty)

mkts() { # workspace, session-id, lines
  local key; key="$HOME/.claude/projects/$(printf '%s' "$1" | tr -c 'A-Za-z0-9' '-')"  # Claude's rule: every non-alphanumeric
  mkdir -p "$key"
  local i; : > "$key/$2.jsonl"
  for ((i=0;i<$3;i++)); do echo '{"type":"user"}' >> "$key/$2.jsonl"; done
}

@test "resumes the workspace transcript by id instead of starting fresh" {
  mkts "$HOME/dev/agent-alpha" "aaaaaaaa-1111" 200
  ( cd "$HOME/dev/agent-alpha" && "$REPO/bin/ct" )
  grep -q -- '--resume aaaaaaaa-1111' "$TMUX_STUB_LOG"
}

@test "a stub transcript does not hijack the resume" {
  mkts "$HOME/dev/agent-alpha" "real-0000" 500
  sleep 1
  mkts "$HOME/dev/agent-alpha" "stub-9999" 3      # newer, but tiny
  ( cd "$HOME/dev/agent-alpha" && "$REPO/bin/ct" )
  grep -q -- '--resume real-0000' "$TMUX_STUB_LOG"
  ! grep -q -- 'stub-9999' "$TMUX_STUB_LOG"
}

@test "the newest substantive transcript wins over an older one" {
  mkts "$HOME/dev/agent-alpha" "old-1111" 900
  sleep 1
  mkts "$HOME/dev/agent-alpha" "new-2222" 120
  ( cd "$HOME/dev/agent-alpha" && "$REPO/bin/ct" )
  grep -q -- '--resume new-2222' "$TMUX_STUB_LOG"
}

@test "a conversation of CT_TRIM_AT lines or more is resumed from a shorter copy, the original kept" {
  id=11111111-2222-3333-4444-555555555555
  key="$HOME/.claude/projects/$(printf '%s' "$HOME/dev/agent-alpha" | tr -c 'A-Za-z0-9' '-')"
  mkts "$HOME/dev/agent-alpha" "$id" 60
  ( cd "$HOME/dev/agent-alpha" && CT_TRIM_AT=55 "$REPO/bin/ct" )
  new="$(basename "$(ls "$key"/*.jsonl)" .jsonl)"
  [[ $new != "$id" ]]
  grep -q -- "--resume $new" "$TMUX_STUB_LOG"
  ! grep -q -- "--resume $id" "$TMUX_STUB_LOG"
  ls "$key/$id.jsonl.pre-trim-"*
}

@test "under CT_TRIM_AT, or with it 0, the conversation is resumed as it is" {
  id=11111111-2222-3333-4444-555555555555
  mkts "$HOME/dev/agent-alpha" "$id" 60
  ( cd "$HOME/dev/agent-alpha" && "$REPO/bin/ct" )
  grep -q -- "--resume $id" "$TMUX_STUB_LOG"
  : > "$TMUX_STUB_LOG"; : > "$TMUX_STUB_SESSIONS"
  ( cd "$HOME/dev/agent-alpha" && CT_TRIM_AT=0 "$REPO/bin/ct" )
  grep -q -- "--resume $id" "$TMUX_STUB_LOG"
}

@test "CT_FRESH=1 starts a new conversation despite a transcript" {
  mkts "$HOME/dev/agent-alpha" "aaaaaaaa-1111" 200
  ( cd "$HOME/dev/agent-alpha" && CT_FRESH=1 "$REPO/bin/ct" )
  ! grep -q -- '--resume' "$TMUX_STUB_LOG"
}

@test "caller's own --continue is not doubled with --resume" {
  mkts "$HOME/dev/agent-alpha" "aaaaaaaa-1111" 200
  ( cd "$HOME/dev/agent-alpha" && "$REPO/bin/ct" --continue )
  ! grep -q -- '--resume' "$TMUX_STUB_LOG"
  grep -q -- '--continue' "$TMUX_STUB_LOG"
}

@test "no transcript at all: plain fresh start, no --resume" {
  ( cd "$HOME/dev/agent-alpha" && "$REPO/bin/ct" )
  ! grep -q -- '--resume' "$TMUX_STUB_LOG"
}

# Fedora 43's bash is built without programmable completion: no compgen. A
# BASH_ENV that disables the builtin reproduces that for every script started.
no_compgen() { printf 'enable -n compgen complete 2>/dev/null\n' > "$BATS_TEST_TMPDIR/nocompgen.sh"; export BASH_ENV="$BATS_TEST_TMPDIR/nocompgen.sh"; }

@test "resumes by id where bash has no compgen (Fedora 43)" {
  mkts "$HOME/dev/agent-alpha" "aaaaaaaa-1111" 200
  no_compgen
  ( cd "$HOME/dev/agent-alpha" && "$REPO/bin/ct" )
  grep -q -- '--resume aaaaaaaa-1111' "$TMUX_STUB_LOG"
}

@test "resumes a workspace whose path has spaces" {
  mkdir -p "$HOME/dev/agent with space"
  mkts "$HOME/dev/agent with space" "bbbbbbbb-2222" 200
  no_compgen
  ( cd "$HOME/dev/agent with space" && "$REPO/bin/ct" )
  grep -q -- '--resume bbbbbbbb-2222' "$TMUX_STUB_LOG"
}

# --- agents: CT_AGENT=opencode, the agent record, ports

record() { cat "$HOME/.local/share/ct/agents/$1"; }

@test "unknown CT_AGENT is refused" {
  run bash -c "cd '$HOME/dev/agent-alpha' && CT_AGENT=vim '$REPO/bin/ct'"
  [ "$status" -eq 2 ]
  [[ "$output" == *"unknown CT_AGENT"* ]]
  ! grep -q new-session "$TMUX_STUB_LOG"
}

@test "opencode: a terminal attached to the shared server, at the workspace root" {
  ( cd "$HOME/dev/agent-alpha/repo-x" && CT_AGENT=opencode "$REPO/bin/ct" )
  grep -q -- "new-session -d -s opencode-agent-alpha -c $HOME/dev/agent-alpha .*opencode attach http://127.0.0.1:4096 --dir $HOME/dev/agent-alpha" "$TMUX_STUB_LOG"
  grep -q -- 'set-option -t opencode-agent-alpha @ct_agent opencode' "$TMUX_STUB_LOG"
  grep -q -- 'set-option -t opencode-agent-alpha @ct_port 4096' "$TMUX_STUB_LOG"
  ! grep -q -- '--name' "$TMUX_STUB_LOG"
  ! grep -q -- '--port' "$TMUX_STUB_LOG"
}

@test "opencode: a healthy server is used as it is, never started twice" {
  ( cd "$HOME/dev/agent-alpha" && CT_AGENT=opencode "$REPO/bin/ct" )
  ( cd "$HOME/dev/agent-alpha-2" && CT_AGENT=opencode "$REPO/bin/ct" )
  ! grep -q -- 'ct-opencode-server' "$TMUX_STUB_LOG"
  grep -q -- "opencode attach http://127.0.0.1:4096 --dir $HOME/dev/agent-alpha-2" "$TMUX_STUB_LOG"
}

@test "opencode: no server answering starts one, in its own session, and waits for it" {
  export CURL_STUB_HEALTH_FAILS=2 CURL_STUB_COUNT="$BATS_TEST_TMPDIR/health.count"
  run bash -c "cd '$HOME/dev/agent-alpha' && CT_AGENT=opencode CT_OPENCODE_SERVER_PORT=4321 '$REPO/bin/ct'"
  [ "$status" -eq 0 ]
  grep -q -- "new-session -d -s ct-opencode-server -c $HOME .*opencode serve --port 4321 --hostname 127.0.0.1" "$TMUX_STUB_LOG"
  grep -q -- 'opencode attach http://127.0.0.1:4321 ' "$TMUX_STUB_LOG"
  [[ "$output" == *"started the opencode server on 127.0.0.1:4321"* ]]
}

@test "opencode: the server loop reopens its terminals after a restart" {
  export CURL_STUB_HEALTH_FAILS=1 CURL_STUB_COUNT="$BATS_TEST_TMPDIR/health.count"
  ( cd "$HOME/dev/agent-alpha" && CT_AGENT=opencode "$REPO/bin/ct" )
  grep -q -- "new-session -d -s ct-opencode-server .*CT_OPENCODE_REFRESH=1 $REPO/bin/ct" "$TMUX_STUB_LOG"
}

@test "CT_OPENCODE_REFRESH reopens terminals on this server, and only those" {
  echo "opencode-agent-alpha" > "$TMUX_STUB_SESSIONS"
  export TMUX_STUB_AGENT=opencode TMUX_STUB_WS="$HOME/dev/agent-alpha" TMUX_STUB_PORT=4096
  run bash -c "cd '$HOME' && CT_OPENCODE_REFRESH=1 '$REPO/bin/ct'"
  [ "$status" -eq 0 ]
  grep -q -- 'kill-session -t =opencode-agent-alpha' "$TMUX_STUB_LOG"
  grep -q -- "new-session -d -s opencode-agent-alpha -c $HOME/dev/agent-alpha .*opencode attach http://127.0.0.1:4096 " "$TMUX_STUB_LOG"
  # a pre-0.7.0 terminal is its own server on its own port: left alone
  : > "$TMUX_STUB_LOG"; echo "opencode-agent-alpha" > "$TMUX_STUB_SESSIONS"
  export TMUX_STUB_PORT=4150
  run bash -c "cd '$HOME' && CT_OPENCODE_REFRESH=1 '$REPO/bin/ct'"
  ! grep -q -- 'kill-session' "$TMUX_STUB_LOG"
  ! grep -q -- 'new-session' "$TMUX_STUB_LOG"
}

@test "opencode: a server that never answers is an error, and nothing is attached" {
  run bash -c "cd '$HOME/dev/agent-alpha' && CT_AGENT=opencode CURL_STUB_FAIL=1 CT_OPENCODE_SERVER_WAIT=1 '$REPO/bin/ct'"
  [ "$status" -ne 0 ]
  [[ "$output" == *"does not answer"* ]]
  ! grep -q -- 'new-session -d -s opencode-agent-alpha' "$TMUX_STUB_LOG"
}

@test "opencode: resumes this workspace's most recent session, by id" {
  export CURL_STUB_LOG="$BATS_TEST_TMPDIR/curl.log"
  export CURL_STUB_SESSIONS='[{"id":"ses_new1","directory":"x"},{"id":"ses_old2","directory":"x"}]'
  run bash -c "cd '$HOME/dev/agent-alpha/repo-x' && CT_AGENT=opencode '$REPO/bin/ct'"
  [ "$status" -eq 0 ]
  grep -q -- '--dir '"$HOME"'/dev/agent-alpha --session ses_new1' "$TMUX_STUB_LOG"
  ! grep -q -- 'ses_old2' "$TMUX_STUB_LOG"
  # asked for THIS workspace's sessions, not every workspace's
  grep -q -- "http://127.0.0.1:4096/session?directory=$HOME/dev/agent-alpha$" "$CURL_STUB_LOG"
  [[ "$output" == *"resuming ses_new1"* ]]
}

@test "opencode: no session yet opens a fresh terminal" {
  ( cd "$HOME/dev/agent-alpha" && CT_AGENT=opencode "$REPO/bin/ct" )
  ! grep -q -- '--session' "$TMUX_STUB_LOG"
}

@test "opencode: CT_FRESH and the caller's own session flag skip the pick" {
  export CURL_STUB_SESSIONS='[{"id":"ses_new1"}]'
  ( cd "$HOME/dev/agent-alpha" && CT_AGENT=opencode CT_FRESH=1 "$REPO/bin/ct" )
  ! grep -q -- 'ses_new1' "$TMUX_STUB_LOG"
  : > "$TMUX_STUB_SESSIONS"; : > "$TMUX_STUB_LOG"
  ( cd "$HOME/dev/agent-alpha" && CT_AGENT=opencode "$REPO/bin/ct" -s ses_123 )
  ! grep -q -- 'ses_new1' "$TMUX_STUB_LOG"
  grep -q -- '-s ses_123' "$TMUX_STUB_LOG"
}

@test "opencode starts beside a running claude session, not attached to it" {
  echo "claude-agent-alpha" > "$TMUX_STUB_SESSIONS"
  export TMUX_STUB_WS="$HOME/dev/agent-alpha"
  run bash -c "cd '$HOME/dev/agent-alpha' && CT_AGENT=opencode '$REPO/bin/ct'"
  [ "$status" -eq 0 ]
  grep -q -- 'new-session -d -s opencode-agent-alpha ' "$TMUX_STUB_LOG"
  [[ "$output" != *"already running"* ]]
}

@test "reattaching an opencode session prints how to reach the server" {
  echo "opencode-agent-alpha" > "$TMUX_STUB_SESSIONS"
  export TMUX_STUB_WS="$HOME/dev/agent-alpha"
  run bash -c "cd '$HOME/dev/agent-alpha' && CT_AGENT=opencode CT_OPENCODE_WEB='https://opencode.example/' '$REPO/bin/ct'"
  [ "$status" -eq 0 ]
  [[ "$output" == *"opencode attach http://127.0.0.1:4096 --dir $HOME/dev/agent-alpha"* ]]
  [[ "$output" == *"opencode web: https://opencode.example/"* ]]
}

@test "opencode: CT_OPENCODE_WEB keeps its {port} placeholder working" {
  echo "opencode-agent-alpha" > "$TMUX_STUB_SESSIONS"
  export TMUX_STUB_WS="$HOME/dev/agent-alpha"
  run bash -c "cd '$HOME/dev/agent-alpha' && CT_AGENT=opencode CT_OPENCODE_WEB='https://code-{port}.example/' '$REPO/bin/ct'"
  [[ "$output" == *"https://code-4096.example/"* ]]
}

@test "record: a claude launch records claude" {
  ( cd "$HOME/dev/agent-alpha" && "$REPO/bin/ct" )
  [ "$(record agent-alpha)" = "claude" ]
}

@test "record: first opencode launch keeps a pre-existing claude agent" {
  mkts "$HOME/dev/agent-alpha" "aaaaaaaa-1111" 200     # claude ran here before records
  ( cd "$HOME/dev/agent-alpha" && CT_AGENT=opencode "$REPO/bin/ct" )
  record agent-alpha | grep -qx claude
  record agent-alpha | grep -qx opencode
}

@test "record: a pre-0.7.0 'opencode <port>' line is kept as it is, not doubled" {
  mkdir -p "$HOME/.local/share/ct/agents"
  printf 'opencode 4150\n' > "$HOME/.local/share/ct/agents/agent-alpha"
  ( cd "$HOME/dev/agent-alpha" && CT_AGENT=opencode "$REPO/bin/ct" )
  [ "$(record agent-alpha)" = "opencode 4150" ]
  grep -q -- 'opencode attach http://127.0.0.1:4096 ' "$TMUX_STUB_LOG"
}

@test "record: opencode in a workspace claude never ran records opencode only" {
  ( cd "$HOME/dev/agent-alpha" && CT_AGENT=opencode "$REPO/bin/ct" )
  ! record agent-alpha | grep -q claude
}

@test "CT_AGENT_FORGET drops one agent and launches nothing" {
  mkts "$HOME/dev/agent-alpha" "aaaaaaaa-1111" 200
  ( cd "$HOME/dev/agent-alpha" && CT_AGENT=opencode "$REPO/bin/ct" )
  : > "$TMUX_STUB_LOG"
  ( cd "$HOME/dev/agent-alpha" && CT_AGENT=opencode CT_AGENT_FORGET=1 "$REPO/bin/ct" )
  [ "$(record agent-alpha)" = "claude" ]
  ! grep -q new-session "$TMUX_STUB_LOG"
}

@test "CT_AGENT_FORGET for claude without a record leaves an empty record" {
  ( cd "$HOME/dev/agent-alpha" && CT_AGENT_FORGET=1 "$REPO/bin/ct" )
  [ -f "$HOME/.local/share/ct/agents/agent-alpha" ]
  [ -z "$(record agent-alpha)" ]
}

# --- wake message (v0.5.0) and pinned sessions

# The command ct handed tmux for a session, decoded back into its words.
cmd_words() { # session-name -> sets the array W
  local line cmd
  line=$(grep -- "new-session -d -s $1 " "$TMUX_STUB_LOG" | tail -1)
  cmd=${line#*" -c "}; cmd=${cmd#* }   # drop "-c <dir> " (dirs in tests have no spaces)
  eval "W=( $cmd )"
}

@test "no CT_WAKE_SINCE (a person running ct): no wake message" {
  mkts "$HOME/dev/agent-alpha" "aaaaaaaa-1111" 200
  ( cd "$HOME/dev/agent-alpha" && "$REPO/bin/ct" )
  cmd_words claude-agent-alpha
  [ "${W[-1]}" = "agent-alpha" ]   # last word is --name's value, no prompt after it
}

@test "resumed after a restart: told the machine restarted, with its last activity" {
  mkts "$HOME/dev/agent-alpha" "aaaaaaaa-1111" 200
  touch -d '-2 hours' "$HOME/.claude/projects/-"*"agent-alpha/aaaaaaaa-1111.jsonl"
  ( cd "$HOME/dev/agent-alpha" && CT_WAKE_SINCE=$(date -d '-10 min' +%s) "$REPO/bin/ct" )
  cmd_words claude-agent-alpha
  [[ "${W[-1]}" == "ct: this machine restarted"* ]]
  [[ "${W[-1]}" == *"Your last activity was 2 h 0 min ago."* ]]
  [[ "${W[-1]}" == *"continue only work the user had already approved"* ]]
  [[ " ${W[*]} " == *" --resume aaaaaaaa-1111 "* ]]
}

@test "resumed after dying while the machine was up: told it was restarted" {
  mkts "$HOME/dev/agent-alpha" "aaaaaaaa-1111" 200
  ( cd "$HOME/dev/agent-alpha" && CT_WAKE_SINCE=$(date -d '-3 days' +%s) "$REPO/bin/ct" )
  cmd_words claude-agent-alpha
  [[ "${W[-1]}" == "ct: your session had ended, and ct-autostart started it again"* ]]
}

@test "CT_WAKE=0, or a fresh session, gets no wake message" {
  mkts "$HOME/dev/agent-alpha" "aaaaaaaa-1111" 200
  ( cd "$HOME/dev/agent-alpha" && CT_WAKE=0 CT_WAKE_SINCE=1 "$REPO/bin/ct" )
  cmd_words claude-agent-alpha
  [ "${W[-1]}" = "agent-alpha" ]
  : > "$TMUX_STUB_LOG"; : > "$TMUX_STUB_SESSIONS"
  ( cd "$HOME/dev/agent-alpha-2" && CT_WAKE_SINCE=1 "$REPO/bin/ct" )   # no transcript
  cmd_words claude-agent-alpha-2
  [ "${W[-1]}" = "agent-alpha-2" ]
}

@test "wake.md replaces the text, placeholders filled" {
  mkts "$HOME/dev/agent-alpha" "aaaaaaaa-1111" 200
  mkdir -p "$HOME/.config/ct"
  printf 'WOKE: {event} at {time}. {gap}' > "$HOME/.config/ct/wake.md"
  ( cd "$HOME/dev/agent-alpha" && CT_WAKE_SINCE=$(date -d '+1 min' +%s) "$REPO/bin/ct" )
  cmd_words claude-agent-alpha
  [[ "${W[-1]}" == "WOKE: this machine restarted at 20"*". Your last activity was "*" ago." ]]
}

@test "opencode: the wake message goes into the resumed session through the API" {
  export CURL_STUB_LOG="$BATS_TEST_TMPDIR/curl.log"
  export CURL_STUB_SESSIONS='[{"id":"ses_new1"}]'
  ( cd "$HOME/dev/agent-alpha" && CT_AGENT=opencode CT_WAKE_SINCE=$(date +%s) "$REPO/bin/ct" )
  # A POST with the body as its body: curl --get would turn the body into a
  # query string and the server would never see the message (seen live, 0.7.0).
  grep -q -- "-X POST .*--data-binary .*http://127.0.0.1:4096/session/ses_new1/prompt_async?directory=$HOME/dev/agent-alpha$" "$CURL_STUB_LOG"
  ! grep -q -- '--get' "$CURL_STUB_LOG"
  grep -q -- '"text":"ct: this machine restarted' "$CURL_STUB_LOG"
  ! grep -q -- '--prompt' "$TMUX_STUB_LOG"
  : > "$TMUX_STUB_LOG"; : > "$TMUX_STUB_SESSIONS"; : > "$CURL_STUB_LOG"
  ( cd "$HOME/dev/agent-alpha" && CT_AGENT=opencode CT_FRESH=1 CT_WAKE_SINCE=$(date +%s) "$REPO/bin/ct" )
  ! grep -q -- 'prompt_async' "$CURL_STUB_LOG"
}

@test "opencode: a workspace path with a space is percent-encoded in the query" {
  export CURL_STUB_LOG="$BATS_TEST_TMPDIR/curl.log"
  mkdir -p "$HOME/dev/agent with space"
  ( cd "$HOME/dev/agent with space" && CT_AGENT=opencode "$REPO/bin/ct" )
  grep -q -- "http://127.0.0.1:4096/session?directory=$HOME/dev/agent%20with%20space$" "$CURL_STUB_LOG"
}

@test "opencode: the wake message survives quotes, backslashes and newlines as JSON" {
  export CURL_STUB_LOG="$BATS_TEST_TMPDIR/curl.log"
  export CURL_STUB_SESSIONS='[{"id":"ses_new1"}]'
  mkdir -p "$HOME/.config/ct"
  printf 'say "hi" \\ then\nnext line' > "$HOME/.config/ct/wake.md"
  ( cd "$HOME/dev/agent-alpha" && CT_AGENT=opencode CT_WAKE_SINCE=$(date +%s) "$REPO/bin/ct" )
  grep -qF -- '"text":"say \"hi\" \\ then\nnext line"' "$CURL_STUB_LOG"
}

@test "pinned: resumes that id under its name, from its dir, and records it" {
  local dir="$HOME/dev/agent-alpha/.claude/worktrees/wt"; mkdir -p "$dir"
  mkts "$dir" "fork-1234" 10                    # a short one still counts: it is named
  ( cd "$dir" && CT_SESSION_ID=fork-1234 CT_NAME=alpha-fork "$REPO/bin/ct" )
  cmd_words claude-alpha-fork
  grep -q -- "new-session -d -s claude-alpha-fork -c $dir " "$TMUX_STUB_LOG"
  [[ " ${W[*]} " == *" --resume fork-1234 --name alpha-fork "* ]]
  [ "$(cat "$HOME/.local/share/ct/sessions/alpha-fork")" = "claude fork-1234 alpha-fork $dir" ]
  # the workspace's own record is untouched
  [ ! -e "$HOME/.local/share/ct/agents/agent-alpha" ]
}

@test "pinned: refused from the wrong dir, without a name, or for opencode" {
  mkdir -p "$HOME/dev/agent-alpha/wt"; mkts "$HOME/dev/agent-alpha/wt" "fork-1234" 10
  run bash -c "cd '$HOME/dev/agent-alpha' && CT_SESSION_ID=fork-1234 CT_NAME=f '$REPO/bin/ct'"
  [ "$status" -eq 1 ]; [[ "$output" == *"run this from the directory it was started in"* ]]
  run bash -c "cd '$HOME/dev/agent-alpha/wt' && CT_SESSION_ID=fork-1234 '$REPO/bin/ct'"
  [ "$status" -eq 2 ]
  run bash -c "cd '$HOME/dev/agent-alpha/wt' && CT_AGENT=opencode CT_SESSION_ID=fork-1234 CT_NAME=f '$REPO/bin/ct'"
  [ "$status" -eq 2 ]
  run bash -c "cd '$HOME/dev/agent-alpha/wt' && CT_SESSION_ID=fork-1234 CT_NAME='two words' '$REPO/bin/ct'"
  [ "$status" -eq 2 ]
  ! grep -q new-session "$TMUX_STUB_LOG"
}

@test "pinned: CT_AGENT_FORGET drops the record" {
  local dir="$HOME/dev/agent-alpha/wt"; mkdir -p "$dir"; mkts "$dir" "fork-1234" 10
  ( cd "$dir" && CT_SESSION_ID=fork-1234 CT_NAME=alpha-fork "$REPO/bin/ct" )
  ( cd "$dir" && CT_SESSION_ID=fork-1234 CT_NAME=alpha-fork CT_AGENT_FORGET=1 "$REPO/bin/ct" )
  [ ! -e "$HOME/.local/share/ct/sessions/alpha-fork" ]
}

mkpin() { # name session-id dir
  mkdir -p "$HOME/.local/share/ct/sessions"
  printf 'claude %s %s %s\n' "$2" "$1" "$3" > "$HOME/.local/share/ct/sessions/$1"
}

@test "the workspace agent never resumes a conversation pinned here under another name" {
  mkts "$HOME/dev/agent-alpha" "main-1111" 200
  sleep 1
  mkts "$HOME/dev/agent-alpha" "fork-2222" 200       # newer, but a fork's
  mkpin alpha-fork fork-2222 "$HOME/dev/agent-alpha"
  ( cd "$HOME/dev/agent-alpha" && "$REPO/bin/ct" )
  grep -q -- '--resume main-1111' "$TMUX_STUB_LOG"
  ! grep -q -- 'fork-2222' "$TMUX_STUB_LOG"
  # a pin of another directory hides nothing here
  : > "$TMUX_STUB_LOG"; : > "$TMUX_STUB_SESSIONS"
  mkpin alpha-fork fork-2222 "$HOME/dev/agent-alpha/wt"
  ( cd "$HOME/dev/agent-alpha" && "$REPO/bin/ct" )
  grep -q -- '--resume fork-2222' "$TMUX_STUB_LOG"
}

@test "a pin under the workspace's own name decides the workspace agent's conversation" {
  mkts "$HOME/dev/agent-alpha" "coord-1111" 200
  ( cd "$HOME/dev/agent-alpha" && CT_SESSION_ID=coord-1111 CT_NAME=agent-alpha "$REPO/bin/ct" )
  sleep 1
  mkts "$HOME/dev/agent-alpha" "stray-3333" 200      # newer, and pinned by no one
  : > "$TMUX_STUB_LOG"; : > "$TMUX_STUB_SESSIONS"
  ( cd "$HOME/dev/agent-alpha" && "$REPO/bin/ct" )
  grep -q -- '-s claude-agent-alpha .*--resume coord-1111' "$TMUX_STUB_LOG"
  ! grep -q -- 'stray-3333' "$TMUX_STUB_LOG"
}

@test "a shortened conversation keeps its workspace's pin: the next start resumes it, not a newer one" {
  id=11111111-2222-3333-4444-555555555555; fork=99999999-2222-3333-4444-555555555555
  mkts "$HOME/dev/agent-alpha" "$id" 60
  mkts "$HOME/dev/agent-alpha" "$fork" 60
  mkpin agent-alpha "$id" "$HOME/dev/agent-alpha"
  mkpin alpha-fork "$fork" "$HOME/dev/agent-alpha"
  ( cd "$HOME/dev/agent-alpha" && CT_TRIM_AT=55 "$REPO/bin/ct" )
  read -r _ new _ < "$HOME/.local/share/ct/sessions/agent-alpha"
  [ "$new" != "$id" ]
  [ "$(cat "$HOME/.local/share/ct/sessions/agent-alpha")" = "claude $new agent-alpha $HOME/dev/agent-alpha" ]
  grep -q -- "-s claude-agent-alpha .*--resume $new" "$TMUX_STUB_LOG"
  [ "$(cat "$HOME/.local/share/ct/sessions/alpha-fork")" = "claude $fork alpha-fork $HOME/dev/agent-alpha" ]
  sleep 1
  mkts "$HOME/dev/agent-alpha" "stray-3333" 200      # newer, and pinned by no one
  : > "$TMUX_STUB_LOG"; : > "$TMUX_STUB_SESSIONS"
  run bash -c "cd '$HOME/dev/agent-alpha' && '$REPO/bin/ct'"
  [ "$status" -eq 0 ]
  [[ "$output" != *"which is not under"* ]]
  grep -q -- "-s claude-agent-alpha .*--resume $new" "$TMUX_STUB_LOG"
}

@test "pinned: a long conversation is shortened like any other, and its record names the copy" {
  id=11111111-2222-3333-4444-555555555555
  mkts "$HOME/dev/agent-alpha" "$id" 60
  ( cd "$HOME/dev/agent-alpha" && CT_TRIM_AT=55 CT_SESSION_ID="$id" CT_NAME=alpha-fork "$REPO/bin/ct" )
  read -r _ new _ < "$HOME/.local/share/ct/sessions/alpha-fork"
  [ "$new" != "$id" ]
  [ "$(cat "$HOME/.local/share/ct/sessions/alpha-fork")" = "claude $new alpha-fork $HOME/dev/agent-alpha" ]
  grep -q -- "-s claude-alpha-fork .*--resume $new" "$TMUX_STUB_LOG"
  # the next start, from the record as ct-autostart reads it
  : > "$TMUX_STUB_LOG"; : > "$TMUX_STUB_SESSIONS"
  ( cd "$HOME/dev/agent-alpha" && CT_SESSION_ID="$new" CT_NAME=alpha-fork "$REPO/bin/ct" )
  grep -q -- "-s claude-alpha-fork .*--resume $new" "$TMUX_STUB_LOG"
}

@test "a workspace pin whose conversation is gone: the newest is resumed, and ct says why" {
  mkpin agent-alpha gone-0000 "$HOME/dev/agent-alpha"
  mkts "$HOME/dev/agent-alpha" "main-1111" 200
  run bash -c "cd '$HOME/dev/agent-alpha' && '$REPO/bin/ct'"
  [ "$status" -eq 0 ]
  [[ "$output" == *"names gone-0000, which is not under"* ]]
  grep -q -- '--resume main-1111' "$TMUX_STUB_LOG"
}

@test "CT_FRESH drops the pin under the workspace's own name, and only that one" {
  mkts "$HOME/dev/agent-alpha" "coord-1111" 200
  mkpin agent-alpha coord-1111 "$HOME/dev/agent-alpha"
  mkpin alpha-fork fork-2222 "$HOME/dev/agent-alpha"
  ( cd "$HOME/dev/agent-alpha" && CT_FRESH=1 "$REPO/bin/ct" )
  ! grep -q -- '--resume' "$TMUX_STUB_LOG"
  [ ! -e "$HOME/.local/share/ct/sessions/agent-alpha" ]
  [ -e "$HOME/.local/share/ct/sessions/alpha-fork" ]
}

@test "pinned: the workspace agent's name is refused outside the workspace root" {
  local dir="$HOME/dev/agent-alpha/wt"; mkdir -p "$dir"; mkts "$dir" "fork-1234" 10
  run bash -c "cd '$dir' && CT_SESSION_ID=fork-1234 CT_NAME=agent-alpha '$REPO/bin/ct'"
  [ "$status" -eq 2 ]
  [[ "$output" == *"pin a conversation in $dir under another name"* ]]
  ! grep -q new-session "$TMUX_STUB_LOG"
}

# --- where the agent is (v0.6.0): CT_WORKSPACE and WORKSPACE_ROOT

@test "every session is told its workspace and the root, for the conventions' recipe" {
  ( cd "$HOME/dev/agent-alpha/repo-x" && "$REPO/bin/ct" )
  grep -q -- "-e CT_WORKSPACE=$HOME/dev/agent-alpha -e WORKSPACE_ROOT=$HOME/dev " "$TMUX_STUB_LOG"
  : > "$TMUX_STUB_LOG"; : > "$TMUX_STUB_SESSIONS"
  ( cd "$HOME/dev/agent-alpha" && CT_AGENT=opencode "$REPO/bin/ct" )
  grep -q -- "-e CT_WORKSPACE=$HOME/dev/agent-alpha -e WORKSPACE_ROOT=$HOME/dev " "$TMUX_STUB_LOG"
}

@test "a pinned session in a worktree still belongs to the workspace that holds it" {
  local dir="$HOME/dev/agent-alpha/.claude/worktrees/wt"; mkdir -p "$dir"
  mkts "$dir" "fork-1234" 10
  ( cd "$dir" && CT_SESSION_ID=fork-1234 CT_NAME=alpha-fork "$REPO/bin/ct" )
  grep -q -- "-c $dir -e CT_WORKSPACE=$HOME/dev/agent-alpha -e WORKSPACE_ROOT=$HOME/dev " "$TMUX_STUB_LOG"
}

@test "first launch under a root writes the workspace's .envrc, with gcloud kept in the workspace" {
  ( cd "$HOME/dev/agent-alpha/repo-x" && "$REPO/bin/ct" )
  grep -qx "ct_profile=" "$HOME/dev/agent-alpha/.envrc"
  grep -q "direnv allow $HOME/dev/agent-alpha" "$DIRENV_STUB_LOG"
  [[ ! -e "$HOME/dev/agent-alpha/repo-x/.envrc" ]]
}

@test "an existing workspace .envrc is never overwritten" {
  echo 'export MINE=1' > "$HOME/dev/agent-alpha/.envrc"
  ( cd "$HOME/dev/agent-alpha" && "$REPO/bin/ct" )
  [[ "$(cat "$HOME/dev/agent-alpha/.envrc")" == 'export MINE=1' ]]
}

@test "outside all roots no .envrc is written and claude starts directly" {
  ( cd "$HOME/elsewhere" && "$REPO/bin/ct" )
  [[ ! -e "$HOME/elsewhere/.envrc" ]]
  ! grep -q 'direnv exec' "$TMUX_STUB_LOG"
}

@test "the agent starts inside the workspace's environment" {
  ( cd "$HOME/dev/agent-alpha/repo-x" && "$REPO/bin/ct" )
  grep -q -- "-c $HOME/dev/agent-alpha .*direnv exec $HOME/dev/agent-alpha claude " "$TMUX_STUB_LOG"
}

@test "a blocked workspace .envrc warns and starts the agent without it rather than not at all" {
  export DIRENV_STUB_BLOCKED=1
  run run_ct "$HOME/dev/agent-alpha"
  [[ $status -eq 0 ]]
  [[ $output == *"is blocked"*"WITHOUT the workspace's environment"* ]]
  grep -q -- 'new-session -d -s claude-agent-alpha ' "$TMUX_STUB_LOG"
  ! grep -q 'direnv exec' "$TMUX_STUB_LOG"
}

# What a written .envrc asks direnv to `use`, evaluated from its own directory.
envrc_uses() {
  ( cd "$1" && use() { echo "use $*"; }; source_env_if_exists() { :; }
    # shellcheck disable=SC1091
    source ./.envrc )
}

@test "a workspace's .envrc loads no flake, wherever one sits" {
  # Written that way at the first launch: nothing for the migration to remove.
  run run_ct "$HOME/dev/agent-alpha"
  [[ $output != *"workspace flake line is gone"* ]]
  local ws="$HOME/dev/agent-alpha"
  ! grep -q 'use flake' "$ws/.envrc"
  mkdir "$ws/.tools"; touch "$ws/flake.nix" "$ws/.tools/flake.nix"
  [[ -z "$(envrc_uses "$ws")" ]]
}

# The two .envrc forms ct wrote before, each with lines of the workspace's own
# around it.
old_root_envrc() {
  printf '%s\n' 'ct_profile=' \
    '# Tools for the agent outside any clone, if this workspace has a flake of its own.' \
    'if [[ -f flake.nix ]]; then use flake; fi' \
    'export MINE=1' > "$1/.envrc"
}
old_tools_envrc() {
  printf '%s\n' 'ct_profile=' \
    '# my own note' \
    '# Tools for the agent outside any clone, from a flake of the workspace'"'"'s own in' \
    '# .tools/ — never at the workspace root. The workspace is no git repo, so nix' \
    '# copies a flake'"'"'s whole folder into its store on every load that finds it' \
    '# changed; at the root that is every clone and virtualenv, each time.' \
    'if [[ -f .tools/flake.nix ]]; then use flake "$PWD/.tools"; fi' \
    'export MINE=1' > "$1/.envrc"
}

@test "an allowed old .envrc loses ct's flake line and its comment, and keeps every other line" {
  local ws="$HOME/dev/agent-alpha" form
  for form in old_root_envrc old_tools_envrc; do
    $form "$ws"
    # A fresh start each time: with its session listed, ct only re-attaches.
    : > "$DIRENV_STUB_LOG"; : > "$TMUX_STUB_SESSIONS"
    run run_ct "$ws"
    [[ $status -eq 0 ]]
    [[ $output == *"workspace flake line is gone"* ]]
    ! grep -q 'use flake' "$ws/.envrc"
    ! grep -q 'Tools for the agent outside any clone' "$ws/.envrc"
    ! grep -q 'whole folder into its store' "$ws/.envrc"
    grep -qx 'ct_profile=' "$ws/.envrc"
    grep -qx 'export MINE=1' "$ws/.envrc"
    if [[ $form == old_tools_envrc ]]; then grep -qx '# my own note' "$ws/.envrc"; fi
    grep -q "direnv allow $ws" "$DIRENV_STUB_LOG"
    [[ -z "$(envrc_uses "$ws")" ]]
    # A second fresh launch finds nothing to remove.
    : > "$TMUX_STUB_SESSIONS"
    run run_ct "$ws"
    [[ $output != *"workspace flake line is gone"* ]]
  done
}

@test "a blocked old .envrc is left as it is, with a note, and never allowed by ct" {
  local ws="$HOME/dev/agent-alpha"
  old_tools_envrc "$ws"
  local before; before="$(cat "$ws/.envrc")"
  export DIRENV_STUB_BLOCKED=1
  run run_ct "$ws"
  [[ $status -eq 0 ]]
  [[ $output == *"still loads a workspace flake"* ]]
  [[ "$(cat "$ws/.envrc")" == "$before" ]]
  ! grep -q "direnv allow" "$DIRENV_STUB_LOG"
}

@test "a workspace flake left behind is named, wherever it sits" {
  local ws="$HOME/dev/agent-alpha"
  mkdir "$ws/.tools"; touch "$ws/flake.nix" "$ws/.tools/flake.nix"
  run run_ct "$ws"
  [[ $output == *"$ws/flake.nix is a workspace flake, which ct no longer loads"* ]]
  [[ $output == *"$ws/.tools/flake.nix is a workspace flake, which ct no longer loads"* ]]
}

# Evaluate a written .envrc the way direnv would, from its own directory, and
# print where it puts gcloud.
envrc_gcloud() {
  ( cd "$1" && use() { :; }; source_env_if_exists() { :; }
    # shellcheck disable=SC1091
    source ./.envrc && echo "$CLOUDSDK_CONFIG" )
}
envrc_adc() {
  ( cd "$1" && use() { :; }; source_env_if_exists() { :; }
    # shellcheck disable=SC1091
    source ./.envrc && echo "$GOOGLE_APPLICATION_CREDENTIALS" )
}

@test "without a profile, gcloud lives in the workspace itself" {
  ( cd "$HOME/dev/agent-alpha" && "$REPO/bin/ct" )
  [[ "$(envrc_gcloud "$HOME/dev/agent-alpha")" == "$HOME/dev/agent-alpha/.config/gcloud" ]]
}

@test "CT_PROFILE shares one login dir beside the workspaces, outside each of them" {
  ( cd "$HOME/dev/agent-alpha" && CT_PROFILE=acme "$REPO/bin/ct" )
  ( cd "$HOME/dev/agent-alpha-2" && CT_PROFILE=acme "$REPO/bin/ct" )
  grep -qx "ct_profile=acme" "$HOME/dev/agent-alpha/.envrc"
  [[ "$(envrc_gcloud "$HOME/dev/agent-alpha")" == "$HOME/dev/.profiles/acme/gcloud" ]]
  [[ "$(envrc_gcloud "$HOME/dev/agent-alpha-2")" == "$HOME/dev/.profiles/acme/gcloud" ]]
}

envrc_claude() {
  ( cd "$1" && use() { :; }; source_env_if_exists() { :; }; unset CLAUDE_CONFIG_DIR
    # shellcheck disable=SC1091
    source ./.envrc && echo "${CLAUDE_CONFIG_DIR:-unset}" )
}

@test "a profile carries its own Claude config; without one, Claude keeps ~/.claude" {
  ( cd "$HOME/dev/agent-alpha" && CT_PROFILE=acme "$REPO/bin/ct" )
  [[ "$(envrc_claude "$HOME/dev/agent-alpha")" == "$HOME/dev/.profiles/acme/claude" ]]
  ( cd "$HOME/dev/agent-alpha-2" && "$REPO/bin/ct" )
  [[ "$(envrc_claude "$HOME/dev/agent-alpha-2")" == "unset" ]]
}

@test "a profile workspace resumes from the profile's transcripts, not ~/.claude" {
  ( cd "$HOME/dev/agent-alpha" && CT_PROFILE=acme CT_FRESH=1 "$REPO/bin/ct" )
  : > "$TMUX_STUB_LOG"; : > "$TMUX_STUB_SESSIONS"
  key="$HOME/dev/.profiles/acme/claude/projects/$(printf '%s' "$HOME/dev/agent-alpha" | tr -c 'A-Za-z0-9' '-')"
  mkdir -p "$key"; for _ in $(seq 60); do echo '{"type":"user"}'; done > "$key/pppppppp-1111.jsonl"
  mkts "$HOME/dev/agent-alpha" "hhhhhhhh-2222" 200     # one in ~/.claude must NOT be picked
  ( cd "$HOME/dev/agent-alpha" && "$REPO/bin/ct" )
  grep -q -- '--resume pppppppp-1111' "$TMUX_STUB_LOG"
  ! grep -q -- 'hhhhhhhh-2222' "$TMUX_STUB_LOG"
}

@test "a CT_PROFILE that is not a plain name is refused before anything starts" {
  export CT_PROFILE='../x'
  run run_ct "$HOME/dev/agent-alpha"
  [[ $status -eq 2 ]]
  [[ $output == *"not a profile name"* ]]
  [[ ! -e "$HOME/dev/agent-alpha/.envrc" ]]
  ! grep -q new-session "$TMUX_STUB_LOG"
}

@test "application-default credentials follow gcloud, for Go programs that ignore CLOUDSDK_CONFIG" {
  ( cd "$HOME/dev/agent-alpha" && CT_PROFILE=acme "$REPO/bin/ct" )
  [[ "$(envrc_adc "$HOME/dev/agent-alpha")" == "$HOME/dev/.profiles/acme/gcloud/application_default_credentials.json" ]]
}


# --- a resumed conversation comes back in the settings' permission mode -------
# Claude restores the mode a conversation was left in, so one switched to
# accept-edits to approve a single action prompted for every command from then
# on, across restarts (one agent: ten days and counting).

left_in() { # workspace, session-id, mode...: a transcript whose permission-mode records end with the last one
  local key sid="$2" m; key="$HOME/.claude/projects/$(printf '%s' "$1" | tr -c 'A-Za-z0-9' '-')"
  mkts "$1" "$sid" 200
  shift 2
  for m in "$@"; do
    printf '{"type":"permission-mode","permissionMode":"%s","sessionId":"x"}\n' "$m" >> "$key/$sid.jsonl"
  done
}
default_mode() { mkdir -p "$HOME/.claude"; printf '{\n  "permissions" : {\n    "defaultMode" : "%s"\n  }\n}\n' "$1" > "$HOME/.claude/settings.json"; }
# `! grep` in the middle of a bats test never fails it: these do.
passed_mode()    { grep -q -- "--permission-mode $1 " "$TMUX_STUB_LOG" || { echo "expected --permission-mode $1 in: $(cat "$TMUX_STUB_LOG")"; return 1; }; }
no_mode_passed() { if grep -q -- '--permission-mode' "$TMUX_STUB_LOG"; then echo "unexpected --permission-mode in: $(cat "$TMUX_STUB_LOG")"; return 1; fi; }
resumed()        { grep -q -- "--resume $1" "$TMUX_STUB_LOG" || { echo "not resumed: $(cat "$TMUX_STUB_LOG")"; return 1; }; }
again()          { : > "$TMUX_STUB_LOG"; : > "$TMUX_STUB_SESSIONS"; }

@test "a conversation left in accept-edits or manual mode resumes in the settings' default mode" {
  default_mode auto
  left_in "$HOME/dev/agent-alpha" "aaaaaaaa-1111" auto plan acceptEdits
  run run_ct "$HOME/dev/agent-alpha"
  [[ $status -eq 0 ]]
  [[ $output == *"left in acceptEdits mode; resuming it in auto"* ]]
  grep -q -- '--resume aaaaaaaa-1111 --permission-mode auto ' "$TMUX_STUB_LOG"

  again
  left_in "$HOME/dev/agent-alpha" "aaaaaaaa-1111" auto default
  run run_ct "$HOME/dev/agent-alpha"
  [[ $output == *"left in manual mode; resuming it in auto"* ]]
  passed_mode auto
}

@test "a conversation left in auto or in plan mode is resumed as it was" {
  default_mode auto
  left_in "$HOME/dev/agent-alpha" "aaaaaaaa-1111" acceptEdits auto
  ( cd "$HOME/dev/agent-alpha" && "$REPO/bin/ct" )
  resumed aaaaaaaa-1111
  no_mode_passed

  again
  left_in "$HOME/dev/agent-alpha" "aaaaaaaa-1111" auto plan     # someone parked it: it stays parked
  ( cd "$HOME/dev/agent-alpha" && "$REPO/bin/ct" )
  resumed aaaaaaaa-1111
  no_mode_passed
}

@test "without a default mode in the settings, or with CT_KEEP_MODE, the mode is not touched" {
  left_in "$HOME/dev/agent-alpha" "aaaaaaaa-1111" acceptEdits
  ( cd "$HOME/dev/agent-alpha" && "$REPO/bin/ct" )                       # no settings.json at all
  resumed aaaaaaaa-1111
  no_mode_passed

  again
  mkdir -p "$HOME/.claude"; echo '{"permissions":{"allow":["Read"]}}' > "$HOME/.claude/settings.json"
  ( cd "$HOME/dev/agent-alpha" && "$REPO/bin/ct" )                       # settings that name no mode
  resumed aaaaaaaa-1111
  no_mode_passed

  again
  default_mode auto
  ( cd "$HOME/dev/agent-alpha" && CT_KEEP_MODE=1 "$REPO/bin/ct" )
  resumed aaaaaaaa-1111
  no_mode_passed

  again                                                                   # the control: the same state does pass it
  ( cd "$HOME/dev/agent-alpha" && "$REPO/bin/ct" )
  passed_mode auto
}

@test "the caller's own --permission-mode wins over the settings' default" {
  default_mode auto
  left_in "$HOME/dev/agent-alpha" "aaaaaaaa-1111" acceptEdits
  ( cd "$HOME/dev/agent-alpha" && "$REPO/bin/ct" --permission-mode plan )
  grep -q -- '--permission-mode plan' "$TMUX_STUB_LOG"
  [ "$(grep -o -- '--permission-mode' "$TMUX_STUB_LOG" | wc -l)" -eq 1 ]
}

@test "settings that name manual mode, in either spelling, pass it as the command line spells it" {
  default_mode default
  left_in "$HOME/dev/agent-alpha" "aaaaaaaa-1111" acceptEdits
  ( cd "$HOME/dev/agent-alpha" && "$REPO/bin/ct" )
  passed_mode manual

  again
  default_mode manual
  ( cd "$HOME/dev/agent-alpha" && "$REPO/bin/ct" )
  passed_mode manual

  again                                    # left in manual, settings say manual: nothing to change, nothing said
  left_in "$HOME/dev/agent-alpha" "aaaaaaaa-1111" default
  run run_ct "$HOME/dev/agent-alpha"
  [[ $output != *"left in"* ]]
  no_mode_passed
}

@test "a workspace that names its own default mode is left to it" {
  default_mode auto
  left_in "$HOME/dev/agent-alpha" "aaaaaaaa-1111" acceptEdits
  mkdir -p "$HOME/dev/agent-alpha/.claude"
  echo '{"permissions":{"defaultMode":"acceptEdits"}}' > "$HOME/dev/agent-alpha/.claude/settings.json"
  ( cd "$HOME/dev/agent-alpha" && "$REPO/bin/ct" )
  resumed aaaaaaaa-1111
  no_mode_passed

  again
  rm "$HOME/dev/agent-alpha/.claude/settings.json"
  echo '{"permissions":{"defaultMode":"acceptEdits"}}' > "$HOME/dev/agent-alpha/.claude/settings.local.json"
  ( cd "$HOME/dev/agent-alpha" && "$REPO/bin/ct" )
  no_mode_passed
}

@test "settings that name the mode twice are not guessed at" {
  mkdir -p "$HOME/.claude"
  echo '{"permissions":{"defaultMode":"auto"},"other":{"defaultMode":"plan"}}' > "$HOME/.claude/settings.json"
  left_in "$HOME/dev/agent-alpha" "aaaaaaaa-1111" acceptEdits
  ( cd "$HOME/dev/agent-alpha" && "$REPO/bin/ct" )
  resumed aaaaaaaa-1111
  no_mode_passed
}

@test "a conversation Claude holds as a background job is resumed without the flag" {
  default_mode auto
  left_in "$HOME/dev/agent-alpha" "aaaaaaaa-1111-2222" acceptEdits
  mkdir -p "$HOME/.claude/jobs/aaaaaaaa"     # `claude --resume` attaches to it, and exits if given --permission-mode
  ( cd "$HOME/dev/agent-alpha" && "$REPO/bin/ct" )
  resumed aaaaaaaa-1111-2222
  no_mode_passed
}

@test "a transcript with no permission-mode record still resumes" {
  default_mode auto
  mkts "$HOME/dev/agent-alpha" "aaaaaaaa-1111" 200
  run run_ct "$HOME/dev/agent-alpha"
  [[ $status -eq 0 ]]
  resumed aaaaaaaa-1111
  no_mode_passed
}

@test "a profile workspace takes the default mode from the profile's settings" {
  ( cd "$HOME/dev/agent-alpha" && CT_PROFILE=acme CT_FRESH=1 "$REPO/bin/ct" )
  again
  cfg="$HOME/dev/.profiles/acme/claude"
  key="$cfg/projects/$(printf '%s' "$HOME/dev/agent-alpha" | tr -c 'A-Za-z0-9' '-')"
  mkdir -p "$key"; for _ in $(seq 60); do echo '{"type":"user"}'; done > "$key/pppppppp-1111.jsonl"
  echo '{"type":"permission-mode","permissionMode":"acceptEdits","sessionId":"x"}' >> "$key/pppppppp-1111.jsonl"
  echo '{"permissions":{"defaultMode":"auto"}}' > "$cfg/settings.json"
  default_mode plan                                    # the machine's settings must not be the ones read
  ( cd "$HOME/dev/agent-alpha" && "$REPO/bin/ct" )
  grep -q -- '--resume pppppppp-1111 --permission-mode auto ' "$TMUX_STUB_LOG"
}

ran_on() { # workspace, session-id, querySource, model, effort: append one api-request row
  local key; key="$HOME/.claude/projects/$(printf '%s' "$1" | tr -c 'A-Za-z0-9' '-')"
  printf '{"type":"api-request","sessionId":"x","querySource":"%s","params":{"model":"%s","effort":"%s","max_tokens":64000}}\n' "$3" "$4" "$5" >> "$key/$2.jsonl"
}

@test "a resumed conversation comes back on the model and effort its own thread last ran with" {
  mkts "$HOME/dev/agent-alpha" "aaaaaaaa-1111" 200
  ran_on "$HOME/dev/agent-alpha" "aaaaaaaa-1111" repl_main_thread claude-opus-5-5 medium
  ran_on "$HOME/dev/agent-alpha" "aaaaaaaa-1111" repl_main_thread claude-fable-5-1 xhigh
  ran_on "$HOME/dev/agent-alpha" "aaaaaaaa-1111" agent:explore claude-haiku-5-5 low   # a subagent's: not the conversation's
  run run_ct "$HOME/dev/agent-alpha"
  [[ $status -eq 0 ]]
  grep -q -- '--resume aaaaaaaa-1111 --model claude-fable-5-1 --effort xhigh ' "$TMUX_STUB_LOG"
  [[ $output == *"resuming on claude-fable-5-1, xhigh effort, as it last ran"* ]]
}

@test "the caller's own --model or --effort wins, and CT_KEEP_MODEL leaves both to Claude" {
  mkts "$HOME/dev/agent-alpha" "aaaaaaaa-1111" 200
  ran_on "$HOME/dev/agent-alpha" "aaaaaaaa-1111" repl_main_thread claude-fable-5-1 xhigh
  ( cd "$HOME/dev/agent-alpha" && "$REPO/bin/ct" --model claude-sonnet-5-5 )
  [ "$(grep -o -- '--model' "$TMUX_STUB_LOG" | wc -l)" -eq 1 ]
  grep -q -- '--model claude-sonnet-5-5' "$TMUX_STUB_LOG"
  grep -q -- '--effort xhigh ' "$TMUX_STUB_LOG"

  again
  ( cd "$HOME/dev/agent-alpha" && "$REPO/bin/ct" --effort=low )
  grep -q -- '--model claude-fable-5-1 ' "$TMUX_STUB_LOG"
  [ "$(grep -o -- '--effort' "$TMUX_STUB_LOG" | wc -l)" -eq 1 ]

  again
  ( cd "$HOME/dev/agent-alpha" && CT_KEEP_MODEL=1 "$REPO/bin/ct" )
  resumed aaaaaaaa-1111
  if grep -q -- '--model\|--effort' "$TMUX_STUB_LOG"; then echo "unexpected: $(cat "$TMUX_STUB_LOG")"; false; fi
}

@test "settings that name a model keep it; the effort still comes back" {
  mkts "$HOME/dev/agent-alpha" "aaaaaaaa-1111" 200
  ran_on "$HOME/dev/agent-alpha" "aaaaaaaa-1111" repl_main_thread claude-fable-5-1 high
  mkdir -p "$HOME/.claude"; echo '{"model": "us.anthropic.claude-opus-5-5"}' > "$HOME/.claude/settings.json"
  run run_ct "$HOME/dev/agent-alpha"
  if grep -q -- '--model' "$TMUX_STUB_LOG"; then echo "unexpected --model: $(cat "$TMUX_STUB_LOG")"; false; fi
  grep -q -- '--effort high ' "$TMUX_STUB_LOG"
  [[ $output == *"resuming on the model the settings name, high effort"* ]]
}

@test "no request rows, an unknown effort, a fresh start or a background job: nothing is passed" {
  mkts "$HOME/dev/agent-alpha" "aaaaaaaa-1111-2222" 200
  ( cd "$HOME/dev/agent-alpha" && "$REPO/bin/ct" )
  resumed aaaaaaaa-1111-2222
  if grep -q -- '--model\|--effort' "$TMUX_STUB_LOG"; then echo "unexpected: $(cat "$TMUX_STUB_LOG")"; false; fi

  again
  ran_on "$HOME/dev/agent-alpha" "aaaaaaaa-1111-2222" repl_main_thread 'claude-opus-5-5" --x "' 'ultra'
  ( cd "$HOME/dev/agent-alpha" && "$REPO/bin/ct" )
  if grep -q -- '--effort\|--x' "$TMUX_STUB_LOG"; then echo "unexpected: $(cat "$TMUX_STUB_LOG")"; false; fi

  again
  ran_on "$HOME/dev/agent-alpha" "aaaaaaaa-1111-2222" repl_main_thread claude-fable-5-1 xhigh
  ( cd "$HOME/dev/agent-alpha" && CT_FRESH=1 "$REPO/bin/ct" )
  if grep -q -- '--model\|--effort' "$TMUX_STUB_LOG"; then echo "unexpected: $(cat "$TMUX_STUB_LOG")"; false; fi

  again
  mkdir -p "$HOME/.claude/jobs/aaaaaaaa"
  ( cd "$HOME/dev/agent-alpha" && "$REPO/bin/ct" )
  resumed aaaaaaaa-1111-2222
  if grep -q -- '--model\|--effort' "$TMUX_STUB_LOG"; then echo "unexpected: $(cat "$TMUX_STUB_LOG")"; false; fi
}

trusted() { # config file, dirs...: what Claude writes once a person trusted them
  local f="$1" k; shift
  mkdir -p "$(dirname "$f")"; [[ -f $f ]] || echo '{"theme": "dark"}' > "$f"
  for k in "$@"; do jq --arg k "$k" '.projects[$k] = {hasTrustDialogAccepted: true, lastCost: 7}' "$f" > "$f.t" && mv "$f.t" "$f"; done
}
trusts() { jq -r '.projects | to_entries[] | select(.value.hasTrustDialogAccepted) | .key' "$1" | sort | tr '\n' ' '; }
added() { grep -o -- '--add-dir=[^ ]*' "$TMUX_STUB_LOG" | sed 's/.*=//' | tr '\n' ' '; }

@test "every first-level directory but a linked worktree is added, the workspace's own repo first" {
  local ws="$HOME/dev/team-stones"
  mkdir -p "$ws"/{alpha,stones,tools}/.git "$ws"/{notes,here,elsewhere,split} "$ws/.scratch/upstream/.git"
  echo "gitdir: $ws/tools/.git/worktrees/here" > "$ws/here/.git"
  echo "gitdir: $HOME/elsewhere/big/.git/worktrees/elsewhere" > "$ws/elsewhere/.git"
  echo "gitdir: $HOME/gitdirs/split" > "$ws/split/.git"     # a .git file, but no worktree
  trusted "$HOME/.claude.json" "$ws"
  run run_ct "$ws"
  [ "$status" -eq 0 ]
  [ "$(added)" = "$ws/stones $ws/alpha $ws/notes $ws/split $ws/tools " ]
  [[ $output == *"of: stones alpha notes split tools "* ]]
}

@test "the repos of a trusted workspace are trusted with it, and the rest of the config is kept" {
  local ws="$HOME/dev/agent-alpha" cfg="$HOME/.claude.json" before
  mkdir -p "$ws/repo-x/.git"
  trusted "$cfg" "$ws" /elsewhere/other
  run_ct "$ws"
  [ "$(trusts "$cfg")" = "/elsewhere/other $ws $ws/repo-x " ]
  [ "$(jq -r '.theme, .projects["/elsewhere/other"].lastCost' "$cfg" | tr '\n' ' ')" = "dark 7 " ]
  [ "$(stat -c %a "$cfg")" = 600 ]
  before="$(stat -c %i "$cfg")"; : > "$TMUX_STUB_SESSIONS"
  run_ct "$ws"                                   # nothing missing: the file is left alone
  [ "$(stat -c %i "$cfg")" = "$before" ]
  [ "$(added)" = "$ws/repo-x $ws/repo-x " ]
}

@test "the trust goes to the profile's config when the workspace has one" {
  local ws="$HOME/dev/agent-alpha"
  mkdir -p "$ws/repo-x/.git"; echo 'ct_profile=team' > "$ws/.envrc"
  trusted "$HOME/dev/.profiles/team/claude/.claude.json" "$ws"
  run_ct "$ws"
  [ "$(trusts "$HOME/dev/.profiles/team/claude/.claude.json")" = "$ws $ws/repo-x " ]
  [ ! -e "$HOME/.claude.json" ]
  [ "$(added)" = "$ws/repo-x " ]
}

@test "in a workspace that is not trusted yet, nothing is added or trusted" {
  local ws="$HOME/dev/agent-alpha"
  mkdir -p "$ws/repo-x/.git"
  run run_ct "$ws"
  [ "$status" -eq 0 ]; [ -z "$(added)" ]; [ ! -e "$HOME/.claude.json" ]
  [[ $output == *"is not trusted"* ]]
}

@test "the caller's arguments stay whole behind the added directories" {
  local ws="$HOME/dev/agent-alpha"
  trusted "$HOME/.claude.json" "$ws"
  run_ct "$ws" --effort high "fix the gate"
  grep -q -- "claude --add-dir=$ws/repo-x --name agent-alpha --effort high fix" "$TMUX_STUB_LOG"
}

@test "CT_NO_REPO_SKILLS, a workspace without directories and a directory under no root add nothing" {
  mkdir -p "$HOME/elsewhere/repo"
  trusted "$HOME/.claude.json" "$HOME/dev/agent-alpha" "$HOME/dev/agent-alpha-2" "$HOME/elsewhere"
  ( cd "$HOME/dev/agent-alpha" && CT_NO_REPO_SKILLS=1 "$REPO/bin/ct" )
  run_ct "$HOME/dev/agent-alpha-2"
  run_ct "$HOME/elsewhere"
  [ "$(grep -c new-session "$TMUX_STUB_LOG")" -eq 3 ]
  [ -z "$(added)" ]
}

@test "ct --help prints ct's usage and starts no agent" {
  for flag in --help -h; do
    : > "$TMUX_STUB_LOG"
    run run_ct "$HOME/dev/agent-alpha" "$flag"
    [ "$status" -eq 0 ]
    [[ $output == *"Usage:"* && $output == *"CT_PROFILE"* && $output == *"ct-profile --help"* ]]
    ! grep -q 'new-session' "$TMUX_STUB_LOG"
  done
}

@test "ct --help wins among other arguments, but not after --" {
  run run_ct "$HOME/dev/agent-alpha" --model opus --help
  [ "$status" -eq 0 ]
  [[ $output == *"Usage:"* ]]
  ! grep -q 'new-session' "$TMUX_STUB_LOG"
  run run_ct "$HOME/dev/agent-alpha" -- --help
  grep -q 'new-session' "$TMUX_STUB_LOG"
}

@test "while ct-autostart reports a failed Claude login, ct warns whoever starts an agent" {
  echo "~/.claude: the claude.ai login failed at 2026-11-25T01:08:12+00:00: OAuth token has expired." > "$HOME/.ct-login-needed"
  run run_ct "$HOME/dev/agent-alpha"
  [[ $status -eq 0 ]]
  [[ $output == *"WARNING: a Claude login is not working, so agents started now get no Remote Control"* ]]
  [[ $output == *"  ~/.claude: the claude.ai login failed at 2026-11-25T01:08:12+00:00"* ]]
  rm "$HOME/.ct-login-needed"
  run run_ct "$HOME/dev/agent-alpha"
  [[ $output != *"WARNING: a Claude login"* ]]
}
