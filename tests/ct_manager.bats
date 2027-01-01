#!/usr/bin/env bats
# Tests for bin/ct-manager: which subscriptions are out of usage, and what a
# profile manager's watch hands it (docs/profile-managers.md).

setup() {
  REPO="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
  export PATH="$REPO/tests/stubs:$PATH"
  export HOME="$BATS_TEST_TMPDIR/home"
  unset WORKSPACE_ROOT CT_WORKSPACE_ROOT CT_PROFILE CT_FRESH XDG_CONFIG_HOME CLAUDE_CONFIG_DIR
  export TMUX_STUB_LOG="$BATS_TEST_TMPDIR/tmux.log" TMUX_STUB_SESSIONS="$BATS_TEST_TMPDIR/sessions" CT_DETACH=1
  : > "$TMUX_STUB_LOG"; : > "$TMUX_STUB_SESSIONS"
  export CT_WATCH_INTERVAL=1 CT_STATUS_FRESH=0   # every round works status out; a test of sharing sets it
  R="$HOME/dev"; P="$R/.profiles"
  for p in a b c; do mkdir -p "$P/$p/claude"; echo '{"oauthAccount":{"organizationUuid":"0b0b0b0b-0000-0000-0000-00000000000'"${#p}"'"}}' > "$P/$p/claude/.claude.json"; done
  printf 'MANAGED=(a b c)\n' > "$P/managers.conf"
}

ago() { date -u -d "$1" +%Y-%m-%dT%H:%M:%S.000Z; }
ws() { # workspace profile: one on that profile
  mkdir -p "$R/$1"; printf 'ct_profile=%s\n' "$2" > "$R/$1/.envrc"
}
said() { # profile workspace when [limit text]: an assistant turn in its transcript
  local d="$P/$1/claude/projects/$(printf '%s' "$R/$2" | tr -c 'A-Za-z0-9' '-')"
  mkdir -p "$d"
  if [[ -n ${4:-} ]]; then
    jq -cn --arg t "$(ago "$3")" --arg x "$4" '{type:"assistant",timestamp:$t,message:{model:"<synthetic>",content:[{type:"text",text:$x}]}}'
  else
    jq -cn --arg t "$(ago "$3")" '{type:"assistant",timestamp:$t,message:{model:"claude-opus-5-5",content:[{type:"text",text:"done"}]}}'
  fi >> "$d/s.jsonl"
}
weekly() { echo "You've hit your weekly limit · resets $(date -u -d "$1" '+%b %-d, %-I%P') (UTC)"; }
watch_as() { run timeout 5 "$REPO/bin/ct-manager" watch "$1"; }

@test "status: out while the newest limit beats the newest real reply and its reset is ahead" {
  ws w1 a; ws w2 a; ws w3 b
  said a w1 '-2 hours'
  said a w2 '-1 hour' "$(weekly '+2 days')"
  said b w3 '-3 hours' "$(weekly '+1 day')"
  said b w3 '-1 hour'
  run "$REPO/bin/ct-manager" status
  [ "$status" -eq 0 ]
  [[ ${lines[0]} == $'a\tout\t'*$'\tw1 w2' ]]
  [[ ${lines[1]} == $'b\tok\t-\t-\tw3' ]]
  [[ ${lines[2]} == $'c\tok\t-\t-\t' ]]
}

@test "status: a limit whose reset has passed is no longer out" {
  ws w1 a
  said a w1 '-3 hours' "You've hit your 5-hour limit · resets $(date -u -d '-1 hour' '+%-I%P') (UTC)"
  run "$REPO/bin/ct-manager" status
  [[ ${lines[0]} == $'a\tok\t-\t'* ]]
}

@test "watch: with nothing armed, the first manager that could take them says OUT, once" {
  ws w1 a; ws w2 a; ws a-manager a
  limit="$(weekly '+2 days')"   # one outage, one reset text, even across an hour
  said a w1 '-10 min' "$limit"
  watch_as b
  [ "$status" -eq 0 ]
  [[ $output == "OUT a "*" w1 w2" ]]
  watch_as b
  [ "$status" -eq 124 ]
  said a w2 '-1 min' "$limit"   # another agent hits the same limit later
  watch_as b
  [ "$status" -eq 124 ]
  watch_as c
  [ "$status" -eq 124 ]
}

@test "watch: an armed pair takes the agents, in order; a site's MIN_OUTAGE waits out a short one" {
  ws w1 a; ws w2 a
  said a w1 '-10 min' "$(weekly '+2 days')"
  echo 'a c' > "$P/managers.armed"
  watch_as c
  [ "$output" = $'TAKE w1 a\nTAKE w2 a' ]
  watch_as b
  [[ $output == "OUT a "* ]]
  : > "$P/managers.armed"; echo 'a b' > "$P/managers.armed"; rm -rf "$P/.managers-state"
  printf 'MANAGED=(a b c)\nMIN_OUTAGE=10800\n' > "$P/managers.conf"
  said a w2 '-1 min' "You've hit your 5-hour limit · resets $(date -u -d '+1 hour' '+%-I:%M%P') (UTC)"
  watch_as b
  [[ $output == "OUT a "* ]]
}

@test "watch: a later manager in order steps in only after the stagger" {
  ws w1 a
  said a w1 '-1 min' "$(weekly '+2 days')"
  printf 'a b\na c\n' > "$P/managers.armed"
  watch_as c
  [ "$status" -eq 124 ]
  watch_as b
  [ "$output" = "TAKE w1 a" ]
}

@test "watch: ONLY keeps a profile to its own workspaces, and a group goes only where all of it may" {
  ws x-one a; ws y-one a; ws y-two a
  said a x-one '-10 min' "$(weekly '+2 days')"
  printf 'MANAGED=(a b c)\nONLY=([b]="x-*")\nTOGETHER=([g]="x-one y-two")\n' > "$P/managers.conf"
  printf 'a b\na c\n' > "$P/managers.armed"
  watch_as b
  [ "$status" -eq 124 ]
  watch_as c
  [ "$output" = $'TAKE x-one a g\nTAKE y-one a\nTAKE y-two a g' ]
}

@test "watch: a group apart on this host is reported once a day, by the first manager" {
  ws x-one a; ws x-two b
  said a x-one '-1 hour'
  printf 'MANAGED=(a b c)\nTOGETHER=([g]="x-one x-two x-remote")\n' > "$P/managers.conf"
  watch_as a
  [ "$output" = "SPLIT g x-one=a x-two=b" ]
  watch_as a
  [ "$status" -eq 124 ]
  watch_as b
  [ "$status" -eq 124 ]
}

@test "watch: a manager that stopped on its own limit is woken through its session once its profile resets" {
  ws a-manager a
  said a a-manager '-5 hours' "You've hit your 5-hour limit · resets $(date -u -d '-30 min' '+%-I:%M%P') (UTC)"
  echo claude-a-manager >> "$TMUX_STUB_SESSIONS"
  watch_as b
  [ "$status" -eq 124 ]
  [ "$(grep -c 'send-keys -t =claude-a-manager: -l -- ct-manager: your subscription has reset' "$TMUX_STUB_LOG")" = 1 ]
  grep -q 'send-keys -t =claude-a-manager: Enter' "$TMUX_STUB_LOG"
}

@test "watch: a manager at a menu is not typed into; WAKE says why, once" {
  ws a-manager a
  said a a-manager '-5 hours' "You've hit your 5-hour limit · resets $(date -u -d '-30 min' '+%-I:%M%P') (UTC)"
  echo claude-a-manager >> "$TMUX_STUB_SESSIONS"
  export TMUX_STUB_SCREENS="$BATS_TEST_TMPDIR/screens"; mkdir -p "$TMUX_STUB_SCREENS"
  printf ' What do you want to do?\n ❯ 1. Stop and wait for limit to reset\n   2. Switch to extra usage\n' > "$TMUX_STUB_SCREENS/claude-a-manager"
  watch_as b
  [[ $output == "WAKE a-manager its session claude-a-manager shows no prompt"* ]]
  ! grep -q send-keys "$TMUX_STUB_LOG"
  watch_as b
  [ "$status" -eq 124 ]
}

@test "watch: once its profile resets, a manager is told to wake its agents that stopped on the limit, once a stop" {
  ws a-manager a; ws w1 a; ws w2 a; ws w3 a
  local five="You've hit your 5-hour limit · resets $(date -u -d '-30 min' '+%-I:%M%P') (UTC)"
  said a w1 '-5 hours' "$five"
  said a w2 '-6 hours'; said a w2 '-5 hours' "$five"
  said a w3 '-5 hours' "$five"; said a w3 '-10 min'
  said a a-manager '-5 hours' "$five"
  watch_as a
  [ "$output" = "RESUME w1 w2" ]
  watch_as a
  [ "$status" -eq 124 ]
  said a w1 '-2 min' "$five"; said a w3 '-1 min'   # stopped again; the profile is back
  watch_as a
  [ "$output" = "RESUME w1" ]
}

@test "watch: an out profile's manager wakes nobody" {
  ws w1 a
  said a w1 '-10 min' "$(weekly '+2 days')"
  watch_as a
  [ "$status" -eq 124 ]
}

@test "watch: CI_PROFILE's manager, back from a limit, is told to re-run CI, once an outage" {
  ws w1 a
  said a w1 '-5 hours' "You've hit your 5-hour limit · resets $(date -u -d '-30 min' '+%-I:%M%P') (UTC)"
  said a w1 '-10 min'
  printf 'MANAGED=(a b c)\nCI_PROFILE=a\nCI_SECRETS=(o/one:gh-x o/two:gh-y)\n' > "$P/managers.conf"
  watch_as b
  [ "$status" -eq 124 ]
  watch_as a
  [[ $output == "RERUN "*" o/one:gh-x o/two:gh-y" ]]
  watch_as a
  [ "$status" -eq 124 ]
}

@test "watch: no RERUN for a limit over a week old, or without CI" {
  ws w1 a
  said a w1 '-8 days' "You've hit your 5-hour limit · resets $(date -u -d '-8 days +2 hours' '+%-I:%M%P') (UTC)"
  said a w1 '-1 days'
  printf 'MANAGED=(a b c)\nCI_PROFILE=a\nCI_SECRETS=(o/one:gh-x)\n' > "$P/managers.conf"
  watch_as a
  [ "$status" -eq 124 ]
  said a w1 '-3 hours' "You've hit your 5-hour limit · resets $(date -u -d '-1 hour' '+%-I:%M%P') (UTC)"
  said a w1 '-10 min'
  printf 'MANAGED=(a b c)\n' > "$P/managers.conf"
  watch_as a
  [ "$status" -eq 124 ]
}

@test "watch: managers and STAYS never move, and an out manager does nothing" {
  ws a-manager a; ws mine a
  said a mine '-10 min' "$(weekly '+2 days')"
  printf 'MANAGED=(a b c)\nSTAYS=("*-manager" mine)\n' > "$P/managers.conf"
  echo 'a b' > "$P/managers.armed"
  watch_as b
  [ "$status" -eq 124 ]
  watch_as a
  [ "$status" -eq 124 ]
}

@test "watch: with HOST, a manager is <profile>-manager-<HOST>, and the old name still wakes until renamed" {
  printf 'HOST=cloud\nMANAGED=(a b c)\n' > "$P/managers.conf"
  ws a-manager a
  said a a-manager '-5 hours' "You've hit your 5-hour limit · resets $(date -u -d '-30 min' '+%-I:%M%P') (UTC)"
  printf 'claude-a-manager\nclaude-a-manager-cloud\n' >> "$TMUX_STUB_SESSIONS"
  watch_as b
  grep -q 'send-keys -t =claude-a-manager: -l' "$TMUX_STUB_LOG"
  rm -rf "$P/.managers-state"; : > "$TMUX_STUB_LOG"
  ws a-manager-cloud a
  said a a-manager-cloud '-5 hours' "You've hit your 5-hour limit · resets $(date -u -d '-30 min' '+%-I:%M%P') (UTC)"
  watch_as b
  grep -q 'send-keys -t =claude-a-manager-cloud: -l' "$TMUX_STUB_LOG"
  ! grep -q 'send-keys -t =claude-a-manager: ' "$TMUX_STUB_LOG"
}

@test "watch: a manager never moves by either name, though STAYS does not list it" {
  printf 'HOST=cloud\nMANAGED=(a b c)\nSTAYS=(mine)\n' > "$P/managers.conf"
  ws a-manager-cloud a; ws a-manager a
  said a a-manager-cloud '-10 min' "$(weekly '+2 days')"
  echo 'a b' > "$P/managers.armed"
  watch_as b
  [ "$status" -eq 124 ]
}

@test "init with HOST makes <profile>-manager-<HOST>" {
  printf 'HOST=cloud\nMANAGED=(a b c)\n' > "$P/managers.conf"
  run "$REPO/bin/ct-manager" init b
  [ "$status" -eq 0 ]
  grep -qx 'ct_profile=b' "$R/b-manager-cloud/.envrc"
  grep -q 'new-session -d -s claude-b-manager-cloud' "$TMUX_STUB_LOG"
}

@test "peers names the other hosts' managers for a group's move" {
  printf 'MANAGED=(a b)\nPEERS=([g]="{profile}-manager-far other")\n' > "$P/managers.conf"
  run "$REPO/bin/ct-manager" peers g b
  [ "$output" = $'b-manager-far\nother' ]
  run "$REPO/bin/ct-manager" peers h b
  [ -z "$output" ]
}

@test "notify hands a group's message to the target's manager on this host, whose watch says NOTIFY once" {
  printf 'HOST=cloud\nMANAGED=(a b c)\nPEERS=([g]="{profile}-manager-hat {profile}-manager-bol")\n' > "$P/managers.conf"
  ws b-manager-cloud b
  run "$REPO/bin/ct-manager" notify g b
  [ "$status" -eq 0 ]
  [[ $output == "b-manager-cloud tells b-manager-hat b-manager-bol"* ]]
  watch_as b
  [ "$output" = "NOTIFY g b b-manager-hat b-manager-bol" ]
  watch_as b
  [ "$status" -eq 124 ]
  watch_as a
  [ "$status" -eq 124 ]
}

@test "notify without the target's manager on this host says to tell the person" {
  printf 'HOST=cloud\nMANAGED=(a b c)\nPEERS=([g]="{profile}-manager-hat")\n' > "$P/managers.conf"
  run "$REPO/bin/ct-manager" notify g b
  [ "$status" -eq 3 ]
  [[ $output == "no manager of b on this host (b-manager-cloud)"*"tell the person"*"b-manager-hat"* ]]
  [ -z "$(ls "$P/.managers-state" 2>/dev/null)" ]
}

@test "notify for a group without peers has nobody to tell" {
  run "$REPO/bin/ct-manager" notify g b
  [ "$status" -eq 0 ]
  [[ $output == *"nobody to tell"* ]]
}

@test "init makes the manager workspace with the brief, trusted, and starts it on the profile" {
  run "$REPO/bin/ct-manager" init b
  [ "$status" -eq 0 ]
  [ "$(readlink -f "$R/b-manager/CLAUDE.md")" = "$(readlink -f "$REPO/docs/profile-managers.md")" ]
  jq -e '.projects["'"$R/b-manager"'"].hasTrustDialogAccepted' "$P/b/claude/.claude.json"
  grep -qx 'ct_profile=b' "$R/b-manager/.envrc"
  grep -q 'new-session -d -s claude-b-manager' "$TMUX_STUB_LOG"
}

@test "ct-manager --help prints its commands" {
  run "$REPO/bin/ct-manager" --help
  [ "$status" -eq 0 ]
  [[ $output == *"ct-manager watch"* && $output == *"TOGETHER"* && $output != *"set -uo"* ]]
}

@test "watch: by default an armed pair moves at once, however soon the limit resets" {
  ws w1 a
  said a w1 '-1 min' "You've hit your 5-hour limit · resets $(date -u -d '+1 hour' '+%-I:%M%P') (UTC)"
  echo 'a b' > "$P/managers.armed"
  watch_as b
  [ "$output" = "TAKE w1 a" ]
}

@test "watch: when CI_PROFILE is out, the first manager that is not says CI, once per outage" {
  ws w1 a
  said a w1 '-10 min' "$(weekly '+2 days')"
  printf 'MANAGED=(a b c)\nCI_PROFILE=a\nCI_SECRETS=(o/one:gh-x o/two:gh-y)\n' > "$P/managers.conf"
  watch_as c
  [ "$status" -eq 124 ]
  watch_as b
  [[ ${lines[0]} == "OUT a "*" w1" ]]
  [[ ${lines[1]} == "CI a "*" o/one o/two" ]]
  watch_as b
  [ "$status" -eq 124 ]
}

@test "watch: CI on a profile that is ok says nothing" {
  ws w1 a
  said a w1 '-10 min' "$(weekly '+2 days')"
  printf 'MANAGED=(a b c)\nCI_PROFILE=b\nCI_SECRETS=(o/one:gh-x)\n' > "$P/managers.conf"
  watch_as b
  [ "${#lines[@]}" -eq 1 ]
  [[ $output == "OUT a "* ]]
}

ci_setup() { # gh stubs that log their argv and the secret they were handed
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  for g in gh-x gh-y; do
    printf '#!/usr/bin/env bash\n[ -n "${GH_FAIL:-}" ] && [ "$GH_FAIL" = "%s" ] && exit 1\necho "%s $* <$(cat)>" >> "%s"\n' \
      "$g" "$g" "$BATS_TEST_TMPDIR/gh.log" > "$BATS_TEST_TMPDIR/bin/$g"
    chmod +x "$BATS_TEST_TMPDIR/bin/$g"
  done
  export PATH="$BATS_TEST_TMPDIR/bin:$PATH" TMUX_STUB_SCREENS="$BATS_TEST_TMPDIR/screens" CT_CI_WAIT=1
  mkdir -p "$TMUX_STUB_SCREENS"
  printf 'MANAGED=(a b c)\nCI_PROFILE=a\nCI_SECRETS=(o/one:gh-x o/two:gh-y)\n' > "$P/managers.conf"
}

@test "ci names the CI review's profile and repos" {
  ci_setup
  run "$REPO/bin/ct-manager" ci
  [ "$output" = "CI a o/one o/two" ]
}

@test "ci login starts setup-token on the profile and prints its sign-in link" {
  ci_setup
  printf ' Use the URL below to sign in\nhttps://claude.ai/oauth/authorize?abc\n Paste code here if prompted\n' > "$TMUX_STUB_SCREENS/ct-ci-token"
  run "$REPO/bin/ct-manager" ci login b
  [ "$status" -eq 0 ]
  [[ ${lines[0]} == "https://claude.ai/oauth/authorize?abc" ]]
  grep -q "new-session -d -s ct-ci-token .*CLAUDE_CONFIG_DIR=$P/b/claude claude setup-token" "$TMUX_STUB_LOG"
}

@test "ci set puts the token in every repo, never shows it, and moves CI_PROFILE" {
  ci_setup
  echo ct-ci-token >> "$TMUX_STUB_SESSIONS"
  printf ' Your OAuth token (valid for 1 year):\n sk-ant-oat01-AbC_d-\n e9ZZ\n Store this token securely. You will not see it again.\n' > "$TMUX_STUB_SCREENS/ct-ci-token"
  run "$REPO/bin/ct-manager" ci set b the-code
  [ "$status" -eq 0 ]
  [[ $output != *sk-ant* ]]
  grep -q -- "send-keys -t =ct-ci-token: -l the-code" "$TMUX_STUB_LOG"
  grep -qx "gh-x secret set CLAUDE_CODE_OAUTH_TOKEN -R o/one <sk-ant-oat01-AbC_d-e9ZZ>" "$BATS_TEST_TMPDIR/gh.log"
  grep -qx "gh-y secret set CLAUDE_CODE_OAUTH_TOKEN -R o/two <sk-ant-oat01-AbC_d-e9ZZ>" "$BATS_TEST_TMPDIR/gh.log"
  grep -qx 'CI_PROFILE=b' "$P/managers.conf"
  ! grep -q 'CI_PROFILE=a' "$P/managers.conf"
  ! grep -q ct-ci-token "$TMUX_STUB_SESSIONS"
}

@test "ci set refuses what is not a token, and keeps CI_PROFILE when a repo fails" {
  ci_setup
  echo ct-ci-token >> "$TMUX_STUB_SESSIONS"
  printf ' Your OAuth token (valid for 1 year):\n Error: invalid code\n Store this token securely.\n' > "$TMUX_STUB_SCREENS/ct-ci-token"
  run "$REPO/bin/ct-manager" ci set b bad
  [ "$status" -eq 2 ]
  [ ! -e "$BATS_TEST_TMPDIR/gh.log" ]
  printf ' Your OAuth token (valid for 1 year):\n sk-ant-oat01-good\n Store this token securely.\n' > "$TMUX_STUB_SCREENS/ct-ci-token"
  GH_FAIL=gh-y run "$REPO/bin/ct-manager" ci set b code
  [ "$status" -eq 2 ]
  [[ $output == *"FAILED to set CLAUDE_CODE_OAUTH_TOKEN in o/two"* ]]
  grep -qx 'CI_PROFILE=a' "$P/managers.conf"
}

@test "status reads only what changed since its last round, and keeps what it found" {
  ws w1 a
  said a w1 '-1 hour' "$(weekly '+2 days')"
  run "$REPO/bin/ct-manager" status
  [[ ${lines[0]} == $'a\tout\t'* ]]
  # a transcript nobody writes to any more is not read again; the outage stays known
  chmod 000 "$P/a/claude/projects/"*/s.jsonl
  run "$REPO/bin/ct-manager" status
  chmod 644 "$P/a/claude/projects/"*/s.jsonl
  [[ ${lines[0]} == $'a\tout\t'* ]]
  # a real reply written since is read, and the profile is back
  said a w1 '-1 min'
  run "$REPO/bin/ct-manager" status
  [[ ${lines[0]} == $'a\tok\t-\t-\tw1' ]]
}

@test "status with nothing kept skips transcripts last written over 8 days ago" {
  ws w1 a; ws w2 b
  said a w1 '-10 days' "$(weekly '-4 days')"
  said b w2 '-1 hour' "$(weekly '+2 days')"
  touch -d '-9 days' "$P/a/claude/projects/"*/s.jsonl
  run "$REPO/bin/ct-manager" status
  [[ ${lines[0]} == $'a\tok\t-\t-\tw1' ]]
  [[ ${lines[1]} == $'b\tout\t'*$'\tw2' ]]
}

@test "watch takes the status another manager worked out while it is fresh" {
  ws w1 a
  said a w1 '-1 hour'
  run "$REPO/bin/ct-manager" status
  [[ ${lines[0]} == $'a\tok\t'* ]]
  said a w1 '-1 min' "$(weekly '+2 days')"
  CT_STATUS_FRESH=3600 watch_as b
  [ "$status" -eq 124 ]                  # the shared status is fresh, and says ok
  CT_STATUS_FRESH=0 watch_as b
  [[ $output == "OUT a "*" w1" ]]        # worked out anew, it is out
}

@test "status costs one find and one jq per profile, however many folders it holds" {
  ws w1 a
  for i in $(seq 1 300); do mkdir -p "$P/a/claude/projects/old-$i"; echo '{"type":"user"}' > "$P/a/claude/projects/old-$i/s.jsonl"; done
  said a w1 '-1 hour' "$(weekly '+2 days')"
  mkdir -p "$BATS_TEST_TMPDIR/bin"   # jq and find that count their runs
  for t in jq find; do
    printf '#!/usr/bin/env bash\necho x >> "%s/%s.runs"\nexec %s "$@"\n' "$BATS_TEST_TMPDIR" "$t" "$(command -v "$t")" > "$BATS_TEST_TMPDIR/bin/$t"
    chmod +x "$BATS_TEST_TMPDIR/bin/$t"
  done
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run "$REPO/bin/ct-manager" status
  [[ ${lines[0]} == $'a\tout\t'* ]]
  [ "$(wc -l < "$BATS_TEST_TMPDIR/jq.runs")" -eq 1 ]     # only a has transcripts: one for its 301 folders, none for b and c
  [ "$(wc -l < "$BATS_TEST_TMPDIR/find.runs")" -eq 1 ]
}
