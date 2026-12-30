#!/usr/bin/env bats
# Tests for bin/ct-profile: the Claude Code half of
# a ct profile (docs/workspace-conventions.md, "Logins belong to a workspace or
# a profile").

setup() {
  REPO="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
  export PATH="$REPO/tests/stubs:$PATH"
  export HOME="$BATS_TEST_TMPDIR/home"
  unset WORKSPACE_ROOT CT_WORKSPACE_ROOT CT_GATEWAY_SETTINGS CT_PROFILE CT_FRESH XDG_CONFIG_HOME
  mkdir -p "$HOME/.claude/skills" "$HOME/dev/agent-alpha"
  ct_envrc agent-alpha ""
  echo '{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"ct-scratch-guard"}]}]},"plansDirectory":".claude/plans"}' > "$HOME/.claude/settings.json"
  export TMUX_STUB_LOG="$BATS_TEST_TMPDIR/tmux.log" TMUX_STUB_SESSIONS="$BATS_TEST_TMPDIR/sessions" CT_DETACH=1
  export DIRENV_STUB_SOURCE=1   # load each .envrc as direnv does: transfer reads what it exports
  : > "$TMUX_STUB_LOG"; : > "$TMUX_STUB_SESSIONS"
  P="$HOME/dev/.profiles"
}

# ct's .envrc for a workspace under the root, on profile $2 (empty: the machine's ~/.claude).
ct_envrc() { # workspace profile
  mkdir -p "$HOME/dev/$1"
  cat > "$HOME/dev/$1/.envrc" <<ENVRC
ct_profile=$2
if [[ -n \$ct_profile ]]; then logins="\${PWD%/*}/.profiles/\$ct_profile"; else logins="\$PWD/.config"; fi
export CLOUDSDK_CONFIG="\$logins/gcloud"
export GOOGLE_APPLICATION_CREDENTIALS="\$CLOUDSDK_CONFIG/application_default_credentials.json"
if [[ -n \$ct_profile ]]; then export CLAUDE_CONFIG_DIR="\$logins/claude"; fi

source_env_if_exists .envrc.local
ENVRC
}
gateway() { # profile: a gateway profile, from the site's settings
  echo '{"env":{"ANTHROPIC_BASE_URL":"https://gw.example"}}' > "$BATS_TEST_TMPDIR/site.json"
  CT_GATEWAY_SETTINGS="$BATS_TEST_TMPDIR/site.json" "$REPO/bin/ct-profile" new "$1" gateway
}

@test "a subscription profile starts from the machine's settings and links its skills, with no login" {
  run "$REPO/bin/ct-profile" new acme
  [ "$status" -eq 0 ]
  jq -e '.hooks.PreToolUse[0].hooks[0].command == "ct-scratch-guard" and .plansDirectory == ".claude/plans"' "$P/acme/claude/settings.json"
  [ -L "$P/acme/claude/skills" ]
  [ ! -e "$P/acme/claude/.credentials.json" ]
  [ "$(stat -c %a "$P/acme/claude/settings.json")" = 600 ]
}

@test "a new profile takes the machine's migration record with its settings" {
  # The machine's file has been through the installer; its owner then put one retired rule back.
  export CT_HOME="$HOME/dev" CT_PREFIX="$HOME/bin"
  echo '{"permissions":{"ask":["Bash(kill*)","Bash(kubectl delete*)"]}}' > "$HOME/.claude/settings.json"
  "$REPO/install.sh" 2>/dev/null
  jq -e '.permissions | has("ask") | not' "$HOME/.claude/settings.json"
  jq '.permissions.ask = ["Bash(kubectl delete*)"]' "$HOME/.claude/settings.json" > "$BATS_TEST_TMPDIR/s" && cp "$BATS_TEST_TMPDIR/s" "$HOME/.claude/settings.json"
  "$REPO/bin/ct-profile" new acme
  grep -qxF "retire-shipped-rules-1" "$P/acme/claude/.ct-migrations"
  # The next install must not take the rule out of the profile's copy.
  run "$REPO/install.sh"
  [ "$status" -eq 0 ]
  jq -e '.permissions.ask == ["Bash(kubectl delete*)"]' "$P/acme/claude/settings.json"
  jq -e '.permissions.ask == ["Bash(kubectl delete*)"]' "$HOME/.claude/settings.json"
}

@test "a gateway profile merges the site's settings and marks itself gateway" {
  echo '{"apiKeyHelper":"cat ~/.key","env":{"ANTHROPIC_BASE_URL":"https://gw.example"}}' > "$BATS_TEST_TMPDIR/site.json"
  run env CT_GATEWAY_SETTINGS="$BATS_TEST_TMPDIR/site.json" "$REPO/bin/ct-profile" new work gateway
  [ "$status" -eq 0 ]
  jq -e '.env.ANTHROPIC_BASE_URL == "https://gw.example" and .ct_profile_kind == "gateway" and .plansDirectory == ".claude/plans"' "$P/work/claude/settings.json"
}

@test "a gateway profile without the site's settings is refused, and nothing is half-made" {
  run "$REPO/bin/ct-profile" new work gateway
  [ "$status" -eq 2 ]
  [[ "$output" == *"CT_GATEWAY_SETTINGS"* ]]
  [ ! -e "$P/work" ]
}

@test "an unknown kind of profile is refused" {
  run "$REPO/bin/ct-profile" new work bedrock
  [ "$status" -eq 2 ]
  [[ "$output" == *"subscription or gateway"* ]]
  [ ! -e "$P/work" ]
}

@test "an existing profile is left as it is" {
  "$REPO/bin/ct-profile" new acme
  echo '{"mine":1}' > "$P/acme/claude/settings.json"
  run "$REPO/bin/ct-profile" new acme
  [ "$status" -eq 0 ]
  jq -e '.mine == 1' "$P/acme/claude/settings.json"
}

@test "a bad profile name is refused" {
  run "$REPO/bin/ct-profile" new '../x'
  [ "$status" -eq 2 ]
  [ ! -e "$HOME/dev/.profiles/../x" ]
}

@test "transfer to a gateway copies the conversations as they are, keeps the originals, and repoints the workspace" {
  gateway acme
  key="$(printf '%s' "$HOME/dev/agent-alpha" | tr -c 'A-Za-z0-9' '-')"
  mkdir -p "$HOME/.claude/projects/$key/memory"; echo '{}' > "$HOME/.claude/projects/$key/s1.jsonl"; echo m > "$HOME/.claude/projects/$key/memory/MEMORY.md"
  run "$REPO/bin/ct-profile" transfer "$HOME/dev/agent-alpha" acme
  [ "$status" -eq 0 ]
  [ -f "$P/acme/claude/projects/$key/s1.jsonl" ]
  [ -f "$P/acme/claude/projects/$key/memory/MEMORY.md" ]
  [ -f "$HOME/.claude/projects/$key/s1.jsonl" ]
  grep -qx 'ct_profile=acme' "$HOME/dev/agent-alpha/.envrc"
  grep -q 'new-session -d -s claude-agent-alpha' "$TMUX_STUB_LOG"
  [[ "$output" == *"transferred from the machine's ~/.claude to acme and started"* ]]
}

linked_transcript() { # dir id: a conversation once linked to Remote Control, and vetoed
  mkdir -p "$1"
  {
    echo '{"type":"user","sessionId":"'"$2"'","message":"hi"}'
    echo '{"type":"bridge-session","sessionId":"'"$2"'","bridgeSessionId":"cse_old","ownerAccountUuid":"a1"}'
    echo '{"type":"history-suppression","sessionId":"'"$2"'","cause":"restored_owner_mismatch"}'
    echo '{"type":"custom-title","customTitle":"agent-alpha","sessionId":"'"$2"'"}'
  } > "$1/$2.jsonl"
}

OLD_ORG=0a0a0a0a-0000-0000-0000-000000000000
NEW_ORG=0b0b0b0b-0000-0000-0000-000000000000
signed_in() { # profile: a claude.ai login in the profile's state, as `claude auth login` leaves it
  echo '{"oauthAccount":{"accountUuid":"acct-new","organizationUuid":"'"$NEW_ORG"'"}}' > "$P/$1/claude/.claude.json"
}
owned_transcript() { # dir id: a conversation that also names its old account and organization
  linked_transcript "$1" "$2"
  {
    echo '{"type":"session-owner","accountUuid":"acct-old","organizationUuid":"'"$OLD_ORG"'","sessionId":"'"$2"'"}'
    echo '{"parentUuid":"u1","attachment":{"type":"credential_org","organizationUuid":"'"$OLD_ORG"'"},"type":"attachment","uuid":"u2","sessionId":"'"$2"'"}'
    echo '{"type":"assistant","uuid":"u3","parentUuid":"u2","sessionId":"'"$2"'","message":"rows like {\"type\":\"session-owner\"} carry the account"}'
    echo '{"parentUuid":null,"logicalParentUuid":"u3","type":"system","subtype":"compact_boundary","content":"Conversation compacted","compactMetadata":{"trigger":"auto","preCompactOrganizations":["'"$OLD_ORG"'"]},"uuid":"u4","sessionId":"'"$2"'"}'
  } >> "$1/$2.jsonl"
  mkdir -p "$1/$2/subagents"
  echo '{"parentUuid":null,"isSidechain":true,"agentId":"a1","attachment":{"type":"credential_org","organizationUuid":"'"$OLD_ORG"'"},"type":"attachment","uuid":"s1","sessionId":"'"$2"'"}' \
    > "$1/$2/subagents/agent-a1.jsonl"
}

@test "transfer copies a conversation's file history too" {
  gateway acme
  key="$(printf '%s' "$HOME/dev/agent-alpha" | tr -c 'A-Za-z0-9' '-')"
  mkdir -p "$HOME/.claude/projects/$key" "$HOME/.claude/file-history/s1"
  echo '{}' > "$HOME/.claude/projects/$key/s1.jsonl"; echo v1 > "$HOME/.claude/file-history/s1/f@v1"
  run "$REPO/bin/ct-profile" transfer "$HOME/dev/agent-alpha" acme
  [ "$status" -eq 0 ]
  [ -f "$P/acme/claude/file-history/s1/f@v1" ]
}

@test "transfer brings the conversation's uploaded files and points its paths at them" {
  gateway acme
  key="$(printf '%s' "$HOME/dev/agent-alpha" | tr -c 'A-Za-z0-9' '-')"
  mkdir -p "$HOME/.claude/projects/$key" "$HOME/.claude/uploads/s1"
  echo pdf > "$HOME/.claude/uploads/s1/a1-offert.pdf"
  echo '{"message":"read '"$HOME"'/.claude/uploads/s1/a1-offert.pdf"}' > "$HOME/.claude/projects/$key/s1.jsonl"
  run "$REPO/bin/ct-profile" transfer "$HOME/dev/agent-alpha" acme
  [ "$status" -eq 0 ]
  [ -f "$P/acme/claude/uploads/s1/a1-offert.pdf" ]
  grep -qF "$P/acme/claude/uploads/s1/a1-offert.pdf" "$P/acme/claude/projects/$key/s1.jsonl"
  grep -qF "$HOME/.claude/uploads/s1/a1-offert.pdf" "$HOME/.claude/projects/$key/s1.jsonl"
}

@test "a relinking transfer files the uploads under the new id, also when ~/.claude is a link" {
  # Moving between two profiles: ~/.claude links to the source, and the
  # transcript spells the source's real path.
  "$REPO/bin/ct-profile" new acme
  signed_in acme
  key="$(printf '%s' "$HOME/dev/agent-alpha" | tr -c 'A-Za-z0-9' '-')"
  old=11111111-1111-1111-1111-111111111111
  mv "$HOME/.claude" "$HOME/real-claude"; ln -s "$HOME/real-claude" "$HOME/.claude"
  linked_transcript "$HOME/.claude/projects/$key" "$old"
  mkdir -p "$HOME/.claude/uploads/$old"; echo png > "$HOME/.claude/uploads/$old/b2-image.png"
  echo '{"type":"user","sessionId":"'"$old"'","message":"see '"$HOME"'/real-claude/uploads/'"$old"'/b2-image.png"}' >> "$HOME/.claude/projects/$key/$old.jsonl"
  run "$REPO/bin/ct-profile" transfer "$HOME/dev/agent-alpha" acme
  [ "$status" -eq 0 ]
  dst="$P/acme/claude/projects/$key"
  new="$(basename "$(ls "$dst"/*.jsonl)" .jsonl)"
  [ -f "$P/acme/claude/uploads/$new/b2-image.png" ]
  grep -qF "$P/acme/claude/uploads/$new/b2-image.png" "$dst/$new.jsonl"
  run grep -c real-claude "$dst/$new.jsonl"
  [ "$output" = 0 ]
}

@test "a transfer to a gateway keeps the Remote Control rows: there is no account to relink to" {
  gateway acme
  key="$(printf '%s' "$HOME/dev/agent-alpha" | tr -c 'A-Za-z0-9' '-')"
  linked_transcript "$HOME/.claude/projects/$key" 11111111-1111-1111-1111-111111111111
  run "$REPO/bin/ct-profile" transfer "$HOME/dev/agent-alpha" acme
  [ "$status" -eq 0 ]
  grep -q bridge-session "$P/acme/claude/projects/$key/11111111-1111-1111-1111-111111111111.jsonl"
}

@test "a transfer to a signed-in profile relinks: each conversation under a new id, without its Remote Control rows" {
  "$REPO/bin/ct-profile" new acme
  signed_in acme
  key="$(printf '%s' "$HOME/dev/agent-alpha" | tr -c 'A-Za-z0-9' '-')"
  src="$HOME/.claude/projects/$key"; old=11111111-1111-1111-1111-111111111111
  linked_transcript "$src" "$old"
  mkdir -p "$src/$old/subagents" "$src/memory" "$HOME/.claude/file-history/$old"
  echo m > "$src/memory/MEMORY.md"; echo v1 > "$HOME/.claude/file-history/$old/f@v1"
  touch -d '2026-01-01 00:00' "$src/$old.jsonl"
  run "$REPO/bin/ct-profile" transfer "$HOME/dev/agent-alpha" acme
  [ "$status" -eq 0 ]
  dst="$P/acme/claude/projects/$key"
  [ ! -e "$dst/$old.jsonl" ]
  new="$(basename "$(ls "$dst"/*.jsonl)" .jsonl)"
  [[ $new =~ ^[0-9a-f-]{36}$ ]]
  run grep -c -e bridge-session -e history-suppression -e "$old" "$dst/$new.jsonl"
  [ "$output" = 0 ]
  jq -e -s 'length == 2 and all(.sessionId == "'"$new"'") and .[1].customTitle == "agent-alpha"' "$dst/$new.jsonl"
  [ "$(stat -c %Y "$dst/$new.jsonl")" = "$(stat -c %Y "$src/$old.jsonl")" ]
  [ -d "$dst/$new/subagents" ]
  [ -f "$dst/memory/MEMORY.md" ]
  [ -f "$P/acme/claude/file-history/$new/f@v1" ]
  grep -q bridge-session "$src/$old.jsonl"
}

@test "a relinking transfer drops the old owner and names the profile's organization, keeping the chain" {
  "$REPO/bin/ct-profile" new acme
  signed_in acme
  key="$(printf '%s' "$HOME/dev/agent-alpha" | tr -c 'A-Za-z0-9' '-')"
  owned_transcript "$HOME/.claude/projects/$key" 11111111-1111-1111-1111-111111111111
  run "$REPO/bin/ct-profile" transfer "$HOME/dev/agent-alpha" acme
  [ "$status" -eq 0 ]
  f="$(ls "$P/acme/claude/projects/$key"/*.jsonl)"
  run grep -c -e '^{"type":"session-owner"' -e "$OLD_ORG" "$f"
  [ "$output" = 0 ]
  jq -e -s 'map(select(.attachment.type == "credential_org")) | length == 1 and .[0].organizationUuid == null and .[0].attachment.organizationUuid == "'"$NEW_ORG"'" and .[0].uuid == "u2"' "$f"
  # a turn that only quotes a row type stays, or the chain from u2 to u3 breaks
  jq -e -s 'any(.uuid == "u3" and .parentUuid == "u2")' "$f"
  # a compaction records the organizations it summarised; the old one there
  # opens the remote session without its history, as surely as an owner row
  jq -e -s 'any(.uuid == "u4" and .compactMetadata.preCompactOrganizations == ["'"$NEW_ORG"'"])' "$f"
  # the subagents are read too: their organization and their parent's id follow
  new="$(basename "$f" .jsonl)"
  s="$P/acme/claude/projects/$key/$new/subagents/agent-a1.jsonl"
  jq -e '.attachment.organizationUuid == "'"$NEW_ORG"'" and .sessionId == "'"$new"'"' "$s"
  grep -q "$OLD_ORG" "$HOME/.claude/projects/$key/11111111-1111-1111-1111-111111111111.jsonl"
  grep -q "$OLD_ORG" "$HOME/.claude/projects/$key/11111111-1111-1111-1111-111111111111/subagents/agent-a1.jsonl"
}

@test "a relinking transfer keeps only the last of the rows Claude Code rewrites every turn" {
  "$REPO/bin/ct-profile" new acme
  signed_in acme
  key="$(printf '%s' "$HOME/dev/agent-alpha" | tr -c 'A-Za-z0-9' '-')"
  d="$HOME/.claude/projects/$key"; id=11111111-1111-1111-1111-111111111111
  mkdir -p "$d"
  {
    for i in 1 2 3; do
      echo '{"type":"user","uuid":"m'"$i"'","sessionId":"'"$id"'","message":"turn '"$i"'"}'
      echo '{"type":"custom-title","customTitle":"agent-alpha","sessionId":"'"$id"'"}'
      echo '{"type":"permission-mode","permissionMode":"mode-'"$i"'","sessionId":"'"$id"'"}'
      echo '{"type":"last-prompt","lastPrompt":"turn '"$i"'","sessionId":"'"$id"'"}'
    done
  } > "$d/$id.jsonl"
  run "$REPO/bin/ct-profile" transfer "$HOME/dev/agent-alpha" acme
  [ "$status" -eq 0 ]
  f="$(ls "$P/acme/claude/projects/$key"/*.jsonl)"
  jq -e -s '(map(select(.type == "user")) | length == 3)
    and (map(select(.type == "custom-title")) | length == 1)
    and (map(select(.type == "permission-mode")) | length == 1 and .[0].permissionMode == "mode-3")
    and (map(select(.type == "last-prompt")) | length == 1 and .[0].lastPrompt == "turn 3")
    and (.[-1].type == "last-prompt")' "$f"
}

@test "a relinking transfer leaves out the rows Claude Code ignores, but the newest main-thread request" {
  "$REPO/bin/ct-profile" new acme
  signed_in acme
  key="$(printf '%s' "$HOME/dev/agent-alpha" | tr -c 'A-Za-z0-9' '-')"
  d="$HOME/.claude/projects/$key"; id=11111111-1111-1111-1111-111111111111
  other=22222222-2222-2222-2222-222222222222
  mkdir -p "$d"
  {
    for i in 1 2 3; do
      echo '{"parentUuid":null,"type":"user","uuid":"m'"$i"'","sessionId":"'"$id"'","message":"turn '"$i"'"}'
      echo '{"type":"queue-operation","operation":"enqueue","sessionId":"'"$id"'"}'
      echo '{"type":"api-request-blob","hash":"h'"$i"'","sessionId":"'"$id"'"}'
      echo '{"type":"api-request","querySource":"repl_main_thread","params":{"model":"model-'"$i"'","effort":"high"},"sessionId":"'"$id"'"}'
      echo '{"type":"api-request","querySource":"agent","params":{"model":"helper"},"sessionId":"'"$id"'"}'
      echo '{"type":"summary","summary":"part '"$i"'","leafUuid":"m'"$i"'"}'
      echo '{"type":"custom-title","customTitle":"alpha","sessionId":"'"$id"'"}'
      echo '{"type":"custom-title","customTitle":"fork","sessionId":"'"$other"'"}'
      echo '{"type":"file-history-snapshot","messageId":"m'"$i"'","snapshot":{}}'
    done
  } > "$d/$id.jsonl"
  run "$REPO/bin/ct-profile" transfer "$HOME/dev/agent-alpha" acme
  [ "$status" -eq 0 ]
  [[ "$output" != *"file checkpoints"* ]]
  f="$(ls "$P/acme/claude/projects/$key"/*.jsonl)"
  jq -e -s '(map(select(.type == "user")) | length == 3)
    and (map(select(.type == "queue-operation" or .type == "api-request-blob")) | length == 0)
    and (map(select(.type == "api-request")) | length == 1
         and .[0].querySource == "repl_main_thread" and .[0].params.model == "model-3")
    and (map(select(.type == "summary")) | length == 3)
    and (map(select(.type == "custom-title")) | length == 2)
    and (map(select(.type == "file-history-snapshot")) | length == 3)' "$f"
}

@test "a relinking transfer leaves out the file checkpoints of a transcript still too long, and says so" {
  "$REPO/bin/ct-profile" new acme
  signed_in acme
  key="$(printf '%s' "$HOME/dev/agent-alpha" | tr -c 'A-Za-z0-9' '-')"
  d="$HOME/.claude/projects/$key"; id=11111111-1111-1111-1111-111111111111
  mkdir -p "$d"
  {
    yes '{"parentUuid":null,"type":"user","message":"x","sessionId":"'"$id"'"}' | head -60000
    yes '{"type":"file-history-snapshot","messageId":"m","snapshot":{}}' | head -50000
  } > "$d/$id.jsonl"
  run "$REPO/bin/ct-profile" transfer "$HOME/dev/agent-alpha" acme
  [ "$status" -eq 0 ]
  [[ "$output" == *"left out its file checkpoints"* ]]
  [[ "$output" != *"without its history"* ]]
  f="$(ls "$P/acme/claude/projects/$key"/*.jsonl)"
  [ "$(wc -l < "$f")" -eq 60000 ]
}

@test "a relinking transfer of a transcript still too long keeps what follows its newest compaction, before it drops checkpoints" {
  "$REPO/bin/ct-profile" new acme
  signed_in acme
  key="$(printf '%s' "$HOME/dev/agent-alpha" | tr -c 'A-Za-z0-9' '-')"
  d="$HOME/.claude/projects/$key"; id=11111111-1111-1111-1111-111111111111
  mkdir -p "$d"
  {
    yes '{"parentUuid":"x","isSidechain":false,"type":"user","uuid":"old","message":"x","sessionId":"'"$id"'"}' | head -110000
    echo '{"parentUuid":"x","isSidechain":false,"type":"assistant","uuid":"kept-1","sessionId":"'"$id"'"}'
    echo '{"parentUuid":null,"logicalParentUuid":"kept-1","isSidechain":false,"type":"system","subtype":"compact_boundary","uuid":"b1","compactMetadata":{"preCompactOrganizations":["'"$OLD_ORG"'"],"preservedMessages":{"allUuids":["kept-1"]}},"sessionId":"'"$id"'"}'
    echo '{"parentUuid":"b1","isSidechain":false,"type":"user","uuid":"s1","isCompactSummary":true,"sessionId":"'"$id"'"}'
    echo '{"parentUuid":"s1","isSidechain":false,"type":"assistant","uuid":"a1","sessionId":"'"$id"'"}'
    echo '{"type":"file-history-snapshot","messageId":"a1","snapshot":{}}'
  } > "$d/$id.jsonl"
  run "$REPO/bin/ct-profile" transfer "$HOME/dev/agent-alpha" acme
  [ "$status" -eq 0 ]
  [[ "$output" == *"newest compaction"* ]]
  [[ "$output" != *"file checkpoints"* && "$output" != *"without its history"* ]]
  f="$(ls "$P/acme/claude/projects/$key"/*.jsonl)"
  [ "$(wc -l < "$f")" -eq 5 ]
  jq -e -s 'map(.uuid // empty) == ["kept-1", "b1", "s1", "a1"]
    and (map(select(.subtype == "compact_boundary"))[0].compactMetadata.preCompactOrganizations == ["'"$NEW_ORG"'"])' "$f"
  [ "$(wc -l < "$d/$id.jsonl")" -eq 110005 ]   # the original keeps every turn
}

# A conversation in the machine's ~/.claude with two compactions, the newest
# preserving one message before it, and the rows a long one gathers.
compacted_transcript() { # dir id
  mkdir -p "$1"
  {
    echo '{"type":"session-owner","accountUuid":"acct","organizationUuid":"org","sessionId":"'"$2"'"}'
    echo '{"type":"bridge-session","sessionId":"'"$2"'","bridgeSessionId":"cse_old"}'
    echo '{"parentUuid":null,"isSidechain":false,"type":"user","uuid":"m1","sessionId":"'"$2"'"}'
    echo '{"parentUuid":null,"logicalParentUuid":"m1","isSidechain":false,"type":"system","subtype":"compact_boundary","uuid":"b0","compactMetadata":{}}'
    echo '{"parentUuid":"b0","isSidechain":false,"type":"user","uuid":"m2","sessionId":"'"$2"'"}'
    echo '{"parentUuid":"m2","isSidechain":false,"type":"assistant","uuid":"p1","sessionId":"'"$2"'"}'
    echo '{"type":"custom-title","customTitle":"alpha","sessionId":"'"$2"'"}'
    echo '{"type":"api-request","querySource":"repl_main_thread","params":{"model":"model-1"},"sessionId":"'"$2"'"}'
    echo '{"type":"file-history-snapshot","messageId":"m2","snapshot":{}}'
    echo '{"parentUuid":"p1","isSidechain":false,"type":"user","uuid":"m3","message":"quotes \"isSidechain\":false","sessionId":"'"$2"'"}'
    echo '{"parentUuid":null,"logicalParentUuid":"m3","isSidechain":false,"type":"system","subtype":"compact_boundary","uuid":"b1","compactMetadata":{"preservedMessages":{"allUuids":["p1"]}}}'
    echo '{"parentUuid":"b1","isSidechain":false,"type":"user","uuid":"s1","isCompactSummary":true,"sessionId":"'"$2"'"}'
    echo '{"parentUuid":"s1","isSidechain":false,"type":"assistant","uuid":"a1","message":"see '"$HOME"'/.claude/uploads/'"$2"'/doc.pdf","sessionId":"'"$2"'"}'
    echo '{"type":"custom-title","customTitle":"alpha","sessionId":"'"$2"'"}'
    echo '{"type":"api-request","querySource":"repl_main_thread","params":{"model":"model-2"},"sessionId":"'"$2"'"}'
    echo '{"type":"queue-operation","operation":"enqueue","sessionId":"'"$2"'"}'
  } > "$1/$2.jsonl"
}

@test "trim keeps what follows the newest compaction, what it preserved and the newest per-turn rows; the original stays" {
  key="$(printf '%s' "$HOME/dev/agent-alpha" | tr -c 'A-Za-z0-9' '-')"
  d="$HOME/.claude/projects/$key"; id=11111111-1111-1111-1111-111111111111
  compacted_transcript "$d" "$id"
  mkdir -p "$d/$id/subagents" "$HOME/.claude/file-history/$id" "$HOME/.claude/uploads/$id"
  echo '{"type":"user","sessionId":"'"$id"'"}' > "$d/$id/subagents/agent-1.jsonl"
  echo v1 > "$HOME/.claude/file-history/$id/x@v1"; echo pdf > "$HOME/.claude/uploads/$id/doc.pdf"
  run env CT_TRIM_AT=5 "$REPO/bin/ct-profile" trim "$d/$id.jsonl"
  [ "$status" -eq 0 ]
  new="${lines[-1]}"
  [[ $new =~ ^[0-9a-f-]{36}$ && $new != "$id" ]]
  [[ "$output" == *"$id had 16 lines; carrying on as $new"* ]]
  [ ! -e "$d/$id.jsonl" ]
  ls "$d/$id.jsonl.pre-trim-"*
  [ "$(wc -l < "$d/$id.jsonl.pre-trim-"*)" -eq 16 ]
  f="$d/$new.jsonl"
  jq -e -s --arg new "$new" 'map(.uuid // empty) == ["p1", "b1", "s1", "a1"]
    and (map(select(.type == "custom-title")) | length == 1)
    and (map(select(.type == "api-request")) | length == 1 and .[0].params.model == "model-2")
    and (map(select(.type == "bridge-session" or .type == "session-owner" or .type == "queue-operation" or .type == "file-history-snapshot")) | length == 0)
    and all(.[]; (.sessionId // $new) == $new)' "$f"
  grep -q "uploads/$new/doc.pdf" "$f"
  grep -q "\"sessionId\":\"$new\"" "$d/$new/subagents/agent-1.jsonl"
  [ -f "$HOME/.claude/file-history/$new/x@v1" ] && [ -f "$HOME/.claude/uploads/$new/doc.pdf" ]
}

@test "trim under its limit keeps every turn, only the rows Claude Code drops go" {
  key="$(printf '%s' "$HOME/dev/agent-alpha" | tr -c 'A-Za-z0-9' '-')"
  d="$HOME/.claude/projects/$key"; id=11111111-1111-1111-1111-111111111111
  compacted_transcript "$d" "$id"
  run "$REPO/bin/ct-profile" trim "$d/$id.jsonl"
  [ "$status" -eq 0 ]
  jq -e -s 'map(.uuid // empty) == ["m1", "b0", "m2", "p1", "m3", "b1", "s1", "a1"]
    and (map(select(.type == "file-history-snapshot")) | length == 1)' "$d/${lines[-1]}.jsonl"
}

@test "trim refuses what is not a conversation in a Claude config" {
  mkdir -p "$BATS_TEST_TMPDIR/x"; echo '{}' > "$BATS_TEST_TMPDIR/x/notes.jsonl"
  run "$REPO/bin/ct-profile" trim "$BATS_TEST_TMPDIR/x/notes.jsonl"
  [ "$status" -eq 2 ]
  run "$REPO/bin/ct-profile" trim
  [ "$status" -eq 2 ]
}

@test "a relinking transfer warns when a transcript is still too long for Remote Control's scan" {
  "$REPO/bin/ct-profile" new acme
  signed_in acme
  key="$(printf '%s' "$HOME/dev/agent-alpha" | tr -c 'A-Za-z0-9' '-')"
  d="$HOME/.claude/projects/$key"; id=11111111-1111-1111-1111-111111111111
  mkdir -p "$d"
  yes '{"type":"user","message":"x","sessionId":"'"$id"'"}' | head -100001 > "$d/$id.jsonl"
  run "$REPO/bin/ct-profile" transfer "$HOME/dev/agent-alpha" acme
  [ "$status" -eq 0 ]
  [[ "$output" == *"without its history"* ]]
}

@test "a transfer from another profile brings its uploads, relinked" {
  "$REPO/bin/ct-profile" new old
  "$REPO/bin/ct-profile" new acme
  signed_in acme
  key="$(printf '%s' "$HOME/dev/agent-alpha" | tr -c 'A-Za-z0-9' '-')"
  id=11111111-1111-1111-1111-111111111111
  ct_envrc agent-alpha old
  owned_transcript "$P/old/claude/projects/$key" "$id"
  mkdir -p "$P/old/claude/uploads/$id"; echo pdf > "$P/old/claude/uploads/$id/c3-avtal.pdf"
  echo '{"type":"user","sessionId":"'"$id"'","message":"read '"$P"'/old/claude/uploads/'"$id"'/c3-avtal.pdf"}' >> "$P/old/claude/projects/$key/$id.jsonl"
  run "$REPO/bin/ct-profile" transfer "$HOME/dev/agent-alpha" acme
  [ "$status" -eq 0 ]
  dst="$P/acme/claude/projects/$key"
  new="$(basename "$(ls "$dst"/*.jsonl)" .jsonl)"
  [ -f "$P/acme/claude/uploads/$new/c3-avtal.pdf" ]
  grep -qF "$P/acme/claude/uploads/$new/c3-avtal.pdf" "$dst/$new.jsonl"
  run grep -c -e "$P/old/" -e "$OLD_ORG" "$dst/$new.jsonl"
  [ "$output" = 0 ]
  [ -f "$P/old/claude/projects/$key/$id.jsonl" ]
}

OLD_FILE=f0f0f0f0-0000-0000-0000-000000000001
sent_row() { # session-id file-id path [sha256]: a SendUserFile result, as Claude Code writes it
  jq -cn --arg s "$1" --arg f "$2" --arg p "$3" --arg h "${4:-}" '{type: "user", uuid: ("u-" + $f), sessionId: $s,
    message: {role: "user", content: [{type: "tool_result", tool_use_id: "t1", content: ("1 file delivered to user.\n  " + $p + " → file_uuid: " + $f)}]},
    toolUseResult: {attachments: [{path: $p, size: 3, media_type: "image/png", file_uuid: $f} + (if $h == "" then {} else {content_sha256: $h} end)]}}'
}
accounts() { # a login for the machine's ~/.claude and one for profile acme, with their storage
  "$REPO/bin/ct-profile" new acme
  signed_in acme
  echo '{"claudeAiOauth":{"accessToken":"tok-old"}}' > "$HOME/.claude/.credentials.json"
  echo '{"claudeAiOauth":{"accessToken":"tok-new"}}' > "$P/acme/claude/.credentials.json"
  export CURL_STUB_ACCOUNTS="$BATS_TEST_TMPDIR/accounts" CURL_STUB_LOG="$BATS_TEST_TMPDIR/curl.log"
  mkdir -p "$CURL_STUB_ACCOUNTS/tok-old" "$CURL_STUB_ACCOUNTS/tok-new"
  key="$(printf '%s' "$HOME/dev/agent-alpha" | tr -c 'A-Za-z0-9' '-')"
  src="$HOME/.claude/projects/$key"; dst="$P/acme/claude/projects/$key"; old=11111111-1111-1111-1111-111111111111
  linked_transcript "$src" "$old"
}

@test "a relinking transfer brings the files the agent sent: downloaded from the old account, uploaded to the new one" {
  accounts
  echo png > "$CURL_STUB_ACCOUNTS/tok-old/$OLD_FILE"
  sent_row "$old" "$OLD_FILE" '/gone/a "b"; c.png' >> "$src/$old.jsonl"
  echo '{"type":"assistant","uuid":"q1","sessionId":"'"$old"'","message":"a row has \"file_uuid\":\"'"$OLD_FILE"'\""}' >> "$src/$old.jsonl"
  mkdir -p "$src/$old/subagents"
  sent_row "$old" "$OLD_FILE" '/gone/a "b"; c.png' > "$src/$old/subagents/agent-a1.jsonl"
  touch -d '2026-01-01 00:00' "$src/$old.jsonl"; before="$(sha256sum < "$src/$old.jsonl")"
  run "$REPO/bin/ct-profile" transfer "$HOME/dev/agent-alpha" acme
  [ "$status" -eq 0 ]
  [[ $output == *"1 file(s) the agent had sent came along"* ]]
  [[ $output != *"unavailable"* ]]
  new="$(basename "$(ls "$dst"/*.jsonl)" .jsonl)"
  for f in "$dst/$new.jsonl" "$dst/$new/subagents/agent-a1.jsonl"; do
    id="$(jq -r 'select(.toolUseResult) | .toolUseResult.attachments[0].file_uuid' "$f")"
    cmp "$CURL_STUB_ACCOUNTS/tok-new/$id" "$CURL_STUB_ACCOUNTS/tok-old/$OLD_FILE"
    jq -e --arg id "$id" 'select(.toolUseResult) | .message.content[0].content | endswith("file_uuid: " + $id)' "$f"
  done
  # one upload for both transcripts, under the file's own name
  [ "$(grep -c file_upload "$CURL_STUB_LOG")" = 1 ]
  grep -qF 'filename="a \"b\"; c.png";type=image/png' "$CURL_STUB_ACCOUNTS/tok-new.forms/$id"
  # a turn that quotes the id keeps its words, the copy its age, the original everything
  jq -e --arg id "$OLD_FILE" 'select(.uuid == "q1") | .message | contains($id)' "$dst/$new.jsonl"
  [ "$(stat -c %Y "$dst/$new.jsonl")" = "$(stat -c %Y "$src/$old.jsonl")" ]
  [ "$(sha256sum < "$src/$old.jsonl")" = "$before" ]
  # no login in any command line or in the output
  run grep -c 'tok-' "$CURL_STUB_LOG"
  [ "$output" = 0 ]
}

@test "a sent file still on disk is used when its hash says it is unchanged, and downloaded when not" {
  accounts
  two=f0f0f0f0-0000-0000-0000-000000000002
  echo same > "$BATS_TEST_TMPDIR/same.png"; echo edited > "$BATS_TEST_TMPDIR/edited.png"
  echo as-sent > "$CURL_STUB_ACCOUNTS/tok-old/$two"
  sent_row "$old" "$OLD_FILE" "$BATS_TEST_TMPDIR/same.png" "$(echo same | sha256sum | cut -d' ' -f1)" >> "$src/$old.jsonl"
  sent_row "$old" "$two" "$BATS_TEST_TMPDIR/edited.png" "$(echo as-sent | sha256sum | cut -d' ' -f1)" >> "$src/$old.jsonl"
  run "$REPO/bin/ct-profile" transfer "$HOME/dev/agent-alpha" acme
  [ "$status" -eq 0 ]
  [[ $output == *"2 file(s) the agent had sent came along"* ]]
  run jq -r 'select(.toolUseResult) | .toolUseResult.attachments[0].file_uuid' "$dst"/*.jsonl
  [ "$(cat "$CURL_STUB_ACCOUNTS/tok-new/${lines[0]}")" = same ]
  [ "$(cat "$CURL_STUB_ACCOUNTS/tok-new/${lines[1]}")" = as-sent ]
  run grep -c "files/$OLD_FILE/content" "$CURL_STUB_LOG"
  [ "$output" = 0 ]
}

@test "a sent file that cannot be brought keeps its id and is named, and the transfer goes on" {
  accounts
  sent_row "$old" "$OLD_FILE" /gone/lost.png >> "$src/$old.jsonl"
  run "$REPO/bin/ct-profile" transfer "$HOME/dev/agent-alpha" acme
  [ "$status" -eq 0 ]
  [[ $output == *"1 file(s) the agent had sent did not"*"/gone/lost.png (not downloaded: "*"404)"* ]]
  [[ $output == *"transferred from"*"to acme and started"* ]]
  grep -q "\"file_uuid\":\"$OLD_FILE\"" "$dst"/*.jsonl
}

@test "a new account that takes no upload, or no time left, keeps the ids and does not fail the transfer" {
  accounts
  echo png > "$CURL_STUB_ACCOUNTS/tok-old/$OLD_FILE"
  sent_row "$old" "$OLD_FILE" /gone/a.png >> "$src/$old.jsonl"
  rm -r "$CURL_STUB_ACCOUNTS/tok-new"
  run "$REPO/bin/ct-profile" transfer "$HOME/dev/agent-alpha" acme
  [ "$status" -eq 0 ]
  [[ $output == *"/gone/a.png (not uploaded: "*"401)"* ]]
  grep -q "\"file_uuid\":\"$OLD_FILE\"" "$dst"/*.jsonl
  "$REPO/bin/ct-profile" new other; signed_in other; : > "$CURL_STUB_LOG"
  CT_TRANSFER_FILES_WAIT=0 run "$REPO/bin/ct-profile" transfer "$HOME/dev/agent-alpha" other
  [ "$status" -eq 0 ]
  [[ $output == *"/gone/a.png (no time left"* ]]
  [ ! -s "$CURL_STUB_LOG" ]
}

@test "a transfer to a gateway leaves the sent files alone: it has no account to store them in" {
  accounts
  gateway gw
  sent_row "$old" "$OLD_FILE" /gone/a.png >> "$src/$old.jsonl"
  run "$REPO/bin/ct-profile" transfer "$HOME/dev/agent-alpha" gw
  [ "$status" -eq 0 ]
  [[ $output != *"file(s)"* ]]
  [ ! -e "$CURL_STUB_LOG" ]
  grep -q "$OLD_FILE" "$P/gw/claude/projects/$key/$old.jsonl"
}

@test "transfer takes a workspace by its bare name, under the root" {
  gateway acme
  key="$(printf '%s' "$HOME/dev/agent-alpha" | tr -c 'A-Za-z0-9' '-')"
  mkdir -p "$HOME/.claude/projects/$key"; echo '{"type":"user"}' > "$HOME/.claude/projects/$key/s1.jsonl"
  cd "$BATS_TEST_TMPDIR"
  run "$REPO/bin/ct-profile" transfer agent-alpha acme
  [ "$status" -eq 0 ]
  [ -f "$P/acme/claude/projects/$key/s1.jsonl" ]
}

@test "ct-profile --help prints its commands" {
  for flag in --help -h help; do
    run "$REPO/bin/ct-profile" "$flag"
    [ "$status" -eq 0 ]
    [[ $output == *"ct-profile new <name>"* && $output == *"ct-profile transfer <workspace> <name>"* ]]
    [[ $output != *"set -euo"* ]]
  done
}

# A workspace that lives in profile $2, with ct's .envrc and one conversation there.
ws_in_profile() { # workspace profile
  local d="$HOME/dev/$1" key
  ct_envrc "$1" "$2"
  key="$(printf '%s' "$d" | tr -c 'A-Za-z0-9' '-')"
  linked_transcript "$P/$2/claude/projects/$key" 22222222-2222-2222-2222-222222222222
  echo "$key"
}
envrc_env() { (cd "$HOME/dev/$1" && DIRENV_STUB_SOURCE=1 direnv exec . sh -c 'echo "$CLAUDE_CONFIG_DIR|$CLOUDSDK_CONFIG|$GOOGLE_APPLICATION_CREDENTIALS"'); }

@test "transfer moves the agent onto the profile's Claude login, and pins its other logins where they were" {
  export DIRENV_STUB_SOURCE=1
  "$REPO/bin/ct-profile" new old; signed_in old
  "$REPO/bin/ct-profile" new new; signed_in new
  key="$(ws_in_profile work old)"
  echo claude-work >> "$TMUX_STUB_SESSIONS"
  run "$REPO/bin/ct-profile" transfer work new
  [ "$status" -eq 0 ]
  grep -qx 'ct_profile=new' "$HOME/dev/work/.envrc"
  [ "$(envrc_env work)" = "$P/new/claude|$P/old/gcloud|$P/old/gcloud/application_default_credentials.json" ]
  [ "$(grep -c '^# >>> ct-profile transfer' "$HOME/dev/work/.envrc")" = 1 ]
  ls "$P/new/claude/projects/$key/"*.jsonl
  jq -e '.projects["'"$HOME/dev/work"'"].hasTrustDialogAccepted and .hasCompletedOnboarding' "$P/new/claude/.claude.json"
  grep -q 'kill-session -t =claude-work' "$TMUX_STUB_LOG"
  grep -q 'new-session -d -s claude-work' "$TMUX_STUB_LOG"
  [ ! -e "$HOME/.ct-noautostart" ]
  ls "$HOME/dev/.profiles/.transfer-backups/work.envrc."*
}

@test "transferring back replaces its block and sets the target's earlier copy aside" {
  export DIRENV_STUB_SOURCE=1
  "$REPO/bin/ct-profile" new old; signed_in old
  "$REPO/bin/ct-profile" new new; signed_in new
  key="$(ws_in_profile work old)"
  "$REPO/bin/ct-profile" transfer work new
  run "$REPO/bin/ct-profile" transfer work old
  [ "$status" -eq 0 ]
  grep -qx 'ct_profile=old' "$HOME/dev/work/.envrc"
  [ "$(envrc_env work)" = "$P/old/claude|$P/old/gcloud|$P/old/gcloud/application_default_credentials.json" ]
  ! grep -q '^export' <(sed -n '/^# >>> ct-profile transfer/,/^# <<< ct-profile transfer/p' "$HOME/dev/work/.envrc")
  [ "$(grep -c '^# >>> ct-profile transfer' "$HOME/dev/work/.envrc")" = 1 ]
  ls -d "$P/old/claude/projects/$key.superseded-"*
  [ "$(ls "$P/old/claude/projects/$key/"*.jsonl | wc -l)" = 1 ]
}

@test "transfer leaves an agent that is mid-turn alone, and says to try again" {
  "$REPO/bin/ct-profile" new old; signed_in old
  "$REPO/bin/ct-profile" new new; signed_in new
  ws_in_profile work old >/dev/null
  echo claude-work >> "$TMUX_STUB_SESSIONS"
  export TMUX_STUB_SCREENS="$BATS_TEST_TMPDIR/screens"; mkdir -p "$TMUX_STUB_SCREENS"
  printf '✻ Working… (3s · esc to interrupt)\n' > "$TMUX_STUB_SCREENS/claude-work"
  run "$REPO/bin/ct-profile" transfer work new
  [ "$status" -eq 3 ]
  grep -qx 'ct_profile=old' "$HOME/dev/work/.envrc"
  ! grep -q kill-session "$TMUX_STUB_LOG"
}

@test "transfer to a subscription profile that is not signed in is refused before the agent is stopped" {
  "$REPO/bin/ct-profile" new old; signed_in old
  "$REPO/bin/ct-profile" new new
  ws_in_profile work old >/dev/null
  echo claude-work >> "$TMUX_STUB_SESSIONS"
  run "$REPO/bin/ct-profile" transfer work new
  [ "$status" -eq 2 ]
  [[ $output == *"new is not signed in"* ]]
  ! grep -q kill-session "$TMUX_STUB_LOG"
  grep -qx 'ct_profile=old' "$HOME/dev/work/.envrc"
}

@test "transfer from the machine's ~/.claude keeps the workspace's own gcloud login, and relinks to the profile" {
  export DIRENV_STUB_SOURCE=1
  "$REPO/bin/ct-profile" new acme; signed_in acme
  key="$(printf '%s' "$HOME/dev/agent-alpha" | tr -c 'A-Za-z0-9' '-')"
  owned_transcript "$HOME/.claude/projects/$key" 11111111-1111-1111-1111-111111111111
  echo '{"projects":{"'"$HOME/dev/agent-alpha"'":{"allowedTools":["x"]}}}' > "$HOME/.claude.json"
  echo claude-agent-alpha >> "$TMUX_STUB_SESSIONS"
  run "$REPO/bin/ct-profile" transfer agent-alpha acme
  [ "$status" -eq 0 ]
  [[ $output == *"transferred from the machine's ~/.claude to acme and started"* ]]
  [ "$(envrc_env agent-alpha)" = "$P/acme/claude|$HOME/dev/agent-alpha/.config/gcloud|$HOME/dev/agent-alpha/.config/gcloud/application_default_credentials.json" ]
  grep -q '^# >>> ct-profile transfer: Claude on acme since .*, from the machine.s ~/.claude' "$HOME/dev/agent-alpha/.envrc"
  # the trust the folder had under the machine's login comes along
  jq -e '.projects["'"$HOME/dev/agent-alpha"'"] | .allowedTools == ["x"] and .hasTrustDialogAccepted' "$P/acme/claude/.claude.json"
  f="$(ls "$P/acme/claude/projects/$key"/*.jsonl)"
  ! grep -q "$OLD_ORG" "$f"
  grep -q 'kill-session -t =claude-agent-alpha' "$TMUX_STUB_LOG"
}

@test "a workspace whose .envrc has no ct_profile= line is refused, and nothing moves" {
  "$REPO/bin/ct-profile" new acme; signed_in acme
  echo 'export FOO=1' > "$HOME/dev/agent-alpha/.envrc"
  echo claude-agent-alpha >> "$TMUX_STUB_SESSIONS"
  run "$REPO/bin/ct-profile" transfer agent-alpha acme
  [ "$status" -eq 2 ]
  [[ $output == *"has no ct_profile= line"* ]]
  ! grep -q kill-session "$TMUX_STUB_LOG"
}

@test "an older .envrc without the Claude line gets it in the transfer's block, so Claude really moves" {
  "$REPO/bin/ct-profile" new acme; signed_in acme
  cat > "$HOME/dev/agent-alpha/.envrc" <<'ENVRC'
ct_profile=
if [[ -n $ct_profile ]]; then logins="${PWD%/*}/.profiles/$ct_profile"; else logins="$PWD/.config"; fi
export CLOUDSDK_CONFIG="$logins/gcloud"
ENVRC
  run "$REPO/bin/ct-profile" transfer agent-alpha acme
  [ "$status" -eq 0 ]
  grep -qx "export CLAUDE_CONFIG_DIR=\"$P/acme/claude\"" "$HOME/dev/agent-alpha/.envrc"
  [ "$(cd "$HOME/dev/agent-alpha" && direnv exec . sh -c 'echo "$CLAUDE_CONFIG_DIR|$CLOUDSDK_CONFIG"')" = "$P/acme/claude|$HOME/dev/agent-alpha/.config/gcloud" ]
}

@test "back on a gateway it was on before, a conversation's newer files are merged in, not skipped" {
  gateway gw1; gateway gw2
  key="$(printf '%s' "$HOME/dev/agent-alpha" | tr -c 'A-Za-z0-9' '-')"; id=s1
  mkdir -p "$HOME/.claude/projects/$key" "$HOME/.claude/uploads/$id"
  echo one > "$HOME/.claude/uploads/$id/a-one.pdf"
  echo '{"type":"user","sessionId":"s1"}' > "$HOME/.claude/projects/$key/$id.jsonl"
  "$REPO/bin/ct-profile" transfer agent-alpha gw1
  "$REPO/bin/ct-profile" transfer agent-alpha gw2
  echo two > "$P/gw2/claude/uploads/$id/b-two.pdf"            # attached while on gw2
  run "$REPO/bin/ct-profile" transfer agent-alpha gw1
  [ "$status" -eq 0 ]
  [ -f "$P/gw1/claude/uploads/$id/a-one.pdf" ]
  [ -f "$P/gw1/claude/uploads/$id/b-two.pdf" ]
}

@test "a relinking transfer between two different login addresses says whose account the history moves to" {
  "$REPO/bin/ct-profile" new acme
  echo '{"oauthAccount":{"accountUuid":"acct-new","organizationUuid":"'"$NEW_ORG"'","emailAddress":"b@example.org"}}' > "$P/acme/claude/.claude.json"
  echo '{"oauthAccount":{"emailAddress":"a@example.com"}}' > "$HOME/.claude.json"
  run "$REPO/bin/ct-profile" transfer agent-alpha acme
  [ "$status" -eq 0 ]
  [[ $output == *"history moves from a@example.com's account to b@example.org's"* ]]
}

trust_dialog() { printf ' Quick safety check: Is this a project you created or one you trust?\n ❯ No, exit\n   Yes, I trust this folder\n Enter to confirm · Esc to cancel\n'; }

@test "a transfer whose trust entry is overwritten before the start writes it again and starts again" {
  export DIRENV_STUB_SOURCE=1 TMUX_STUB_SCREENS="$BATS_TEST_TMPDIR/screens" CT_TRANSFER_TRUST_WAIT=2 CT_TRANSFER_SETTLE=0
  mkdir -p "$TMUX_STUB_SCREENS"
  "$REPO/bin/ct-profile" new old; signed_in old
  "$REPO/bin/ct-profile" new new; signed_in new
  ws_in_profile work old >/dev/null
  # the old agent, stopped; then the first start meets the dialog, the second does not
  trust_dialog > "$TMUX_STUB_SCREENS/claude-work.next"
  printf '──────────── work ─\n❯ \n────────────\n' > "$TMUX_STUB_SCREENS/claude-work.next.next"
  run "$REPO/bin/ct-profile" transfer work new
  [ "$status" -eq 0 ]
  [ "$(grep -c 'new-session -d -s claude-work' "$TMUX_STUB_LOG")" = 2 ]
  [[ $output == *"transferred from old to new and started" ]]
  [[ $output != *"trust dialog"* ]]
  jq -e '.projects["'"$HOME/dev/work"'"].hasTrustDialogAccepted' "$P/new/claude/.claude.json"
}

@test "a transfer that still meets the trust dialog after three starts says so, and never answers it" {
  export DIRENV_STUB_SOURCE=1 TMUX_STUB_SCREENS="$BATS_TEST_TMPDIR/screens" CT_TRANSFER_TRUST_WAIT=1 CT_TRANSFER_SETTLE=0
  mkdir -p "$TMUX_STUB_SCREENS"
  "$REPO/bin/ct-profile" new old; signed_in old
  "$REPO/bin/ct-profile" new new; signed_in new
  ws_in_profile work old >/dev/null
  trust_dialog > "$TMUX_STUB_SCREENS/claude-work"
  run "$REPO/bin/ct-profile" transfer work new
  [ "$status" -eq 0 ]
  [ "$(grep -c 'new-session -d -s claude-work' "$TMUX_STUB_LOG")" = 3 ]
  [[ $output == *"waits at the trust dialog"* ]]
  ! grep -q 'send-keys' "$TMUX_STUB_LOG"
}

# --- a workspace's forks and pinned sessions move with it ---

pin_record() { # name id dir: a pinned session's record, as ct CT_SESSION_ID writes it
  mkdir -p "$HOME/.local/share/ct/sessions"
  printf 'claude %s %s %s\n' "$2" "$1" "$3" > "$HOME/.local/share/ct/sessions/$1"
}
proc_record() { # config pid id dir pane name [start [status]]: Claude Code's record of a running process
  local start="${7:-$(sed 's/^.*) //' "/proc/$2/stat" | awk '{print $20}')}"
  mkdir -p "$1/sessions"
  jq -n --argjson pid "$2" --arg s "$start" --arg id "$3" --arg d "$4" --arg t "$5" --arg n "$6" --arg st "${8:-idle}" \
    '{pid:$pid, procStart:$s, sessionId:$id, cwd:$d, tmux:$t, name:$n, status:$st}' > "$1/sessions/$2.json"
}
FORK=33333333-3333-3333-3333-333333333333

@test "transfer moves a pinned session in a worktree: stopped, copied, its record on the new id, started on the profile" {
  "$REPO/bin/ct-profile" new old; signed_in old
  "$REPO/bin/ct-profile" new new; signed_in new
  ws_in_profile work old >/dev/null
  wt="$HOME/dev/work/repo/.claude/worktrees/x"; mkdir -p "$wt"
  wk="$(printf '%s' "$wt" | tr -c 'A-Za-z0-9' '-')"
  linked_transcript "$P/old/claude/projects/$wk" "$FORK"
  pin_record work-x "$FORK" "$wt"
  printf 'claude-work\nclaude-work-x\n' >> "$TMUX_STUB_SESSIONS"
  run "$REPO/bin/ct-profile" transfer work new
  [ "$status" -eq 0 ]
  [[ $output == *"work-x (pinned) moved with it and started"* ]]
  grep -q 'kill-session -t =claude-work-x' "$TMUX_STUB_LOG"
  read -r a sid name dir < "$HOME/.local/share/ct/sessions/work-x"
  [ "$sid" != "$FORK" ] && [ "$name" = work-x ] && [ "$dir" = "$wt" ]
  [ -f "$P/new/claude/projects/$wk/$sid.jsonl" ]
  jq -e '.projects["'"$wt"'"].hasTrustDialogAccepted' "$P/new/claude/.claude.json"
  [ "$(grep -c 'new-session -d -s claude-work-x' "$TMUX_STUB_LOG")" = 1 ]
}

@test "transfer stops a running fork ct did not know, moves it, and pins it under its Claude name" {
  "$REPO/bin/ct-profile" new old; signed_in old
  "$REPO/bin/ct-profile" new new; signed_in new
  key="$(ws_in_profile work old)"
  linked_transcript "$P/old/claude/projects/$key" "$FORK"
  sleep 300 & pid=$!
  proc_record "$P/old/claude" "$pid" "$FORK" "$HOME/dev/work" "mine:@4.%4" "work-review"
  echo claude-work >> "$TMUX_STUB_SESSIONS"
  run "$REPO/bin/ct-profile" transfer work new
  [ "$status" -eq 0 ]
  [[ $output == *"work-review: a fork of work that ct did not know"* ]]
  grep -q 'kill-pane -t mine:@4.%4' "$TMUX_STUB_LOG"
  ! kill -0 "$pid" 2>/dev/null
  read -r a sid name dir < "$HOME/.local/share/ct/sessions/work-review"
  [ "$sid" != "$FORK" ] && [ "$dir" = "$HOME/dev/work" ]
  [ -f "$P/new/claude/projects/$key/$sid.jsonl" ]
  grep -q 'new-session -d -s claude-work-review' "$TMUX_STUB_LOG"
}

@test "a process record whose pid now belongs to another process is not a fork" {
  "$REPO/bin/ct-profile" new old; signed_in old
  "$REPO/bin/ct-profile" new new; signed_in new
  ws_in_profile work old >/dev/null
  sleep 300 & pid=$!
  proc_record "$P/old/claude" "$pid" "$FORK" "$HOME/dev/work" "" "" 1
  echo claude-work >> "$TMUX_STUB_SESSIONS"
  run "$REPO/bin/ct-profile" transfer work new
  [ "$status" -eq 0 ]
  kill -0 "$pid"; kill "$pid"
  [ ! -d "$HOME/.local/share/ct/sessions" ] || [ -z "$(ls "$HOME/.local/share/ct/sessions")" ]
}

@test "transfer leaves the workspace alone while one of its forks is mid-turn" {
  "$REPO/bin/ct-profile" new old; signed_in old
  "$REPO/bin/ct-profile" new new; signed_in new
  ws_in_profile work old >/dev/null
  sleep 300 & pid=$!
  proc_record "$P/old/claude" "$pid" "$FORK" "$HOME/dev/work" "mine:@4.%4" ""
  export TMUX_STUB_SCREENS="$BATS_TEST_TMPDIR/screens"; mkdir -p "$TMUX_STUB_SCREENS"
  printf '✻ Working… (3s · esc to interrupt)\n' > "$TMUX_STUB_SCREENS/mine:@4.%4"
  run "$REPO/bin/ct-profile" transfer work new
  kill "$pid"
  [ "$status" -eq 3 ]
  [[ $output == *"fork of work"*"mid-turn"* ]]
  grep -qx 'ct_profile=old' "$HOME/dev/work/.envrc"
}

@test "trim moves the pins of the conversation it shortens to the new id, and no other pin" {
  w="$HOME/dev/agent-alpha"; key="$(printf '%s' "$w" | tr -c 'A-Za-z0-9' '-')"
  d="$HOME/.claude/projects/$key"; id=11111111-1111-1111-1111-111111111111
  compacted_transcript "$d" "$id"
  pin_record agent-alpha "$id" "$w"
  pin_record alpha-fork "$FORK" "$w"
  pin_record elsewhere "$id" "$HOME/dev/agent-beta"   # the same id, of another directory's copy
  run "$REPO/bin/ct-profile" trim "$d/$id.jsonl"
  [ "$status" -eq 0 ]
  new="${lines[-1]}"
  [ "$(cat "$HOME/.local/share/ct/sessions/agent-alpha")" = "claude $new agent-alpha $w" ]
  [ "$(cat "$HOME/.local/share/ct/sessions/alpha-fork")" = "claude $FORK alpha-fork $w" ]
  [ "$(cat "$HOME/.local/share/ct/sessions/elsewhere")" = "claude $id elsewhere $HOME/dev/agent-beta" ]
}

# Observed 2026-12-29: a start had shortened the main conversation of a workspace
# with a fork, its pin kept the old id, and the next transfer could not follow it.
@test "a workspace with two pinned conversations is shortened, restarted and moved, each under its own pin" {
  "$REPO/bin/ct-profile" new old; signed_in old
  "$REPO/bin/ct-profile" new new; signed_in new
  key="$(ws_in_profile work old)"; w="$HOME/dev/work"
  main=22222222-2222-2222-2222-222222222222
  linked_transcript "$P/old/claude/projects/$key" "$FORK"
  echo '{"type":"user","uuid":"in-main","sessionId":"'"$main"'"}' >> "$P/old/claude/projects/$key/$main.jsonl"
  echo '{"type":"user","uuid":"in-fork","sessionId":"'"$FORK"'"}' >> "$P/old/claude/projects/$key/$FORK.jsonl"
  pin_record work "$main" "$w"
  pin_record work-fork "$FORK" "$w"
  pin_of() { local id; read -r _ id _ < "$HOME/.local/share/ct/sessions/$1"; echo "$id"; }
  for _ in 1 2; do   # two starts, each shortening it again
    : > "$TMUX_STUB_SESSIONS"
    (cd "$w" && CLAUDE_CONFIG_DIR="$P/old/claude" CT_TRIM_AT=1 "$REPO/bin/ct")
    (cd "$w" && CLAUDE_CONFIG_DIR="$P/old/claude" CT_TRIM_AT=1 CT_SESSION_ID="$(pin_of work-fork)" CT_NAME=work-fork "$REPO/bin/ct")
    grep -q in-main "$P/old/claude/projects/$key/$(pin_of work).jsonl"
    grep -q in-fork "$P/old/claude/projects/$key/$(pin_of work-fork).jsonl"
  done
  [ "$(pin_of work)" != "$main" ] && [ "$(pin_of work-fork)" != "$FORK" ]
  : > "$TMUX_STUB_LOG"
  run "$REPO/bin/ct-profile" transfer work new
  [ "$status" -eq 0 ]
  [[ $output != *"names conversation"* ]]
  grep -q in-main "$P/new/claude/projects/$key/$(pin_of work).jsonl"
  grep -q in-fork "$P/new/claude/projects/$key/$(pin_of work-fork).jsonl"
  grep -q -- "-s claude-work .*--resume $(pin_of work) " "$TMUX_STUB_LOG"
  grep -q -- "-s claude-work-fork .*--resume $(pin_of work-fork) " "$TMUX_STUB_LOG"
}

@test "a pinned record naming a conversation no profile holds is reported, not started" {
  "$REPO/bin/ct-profile" new old; signed_in old
  "$REPO/bin/ct-profile" new new; signed_in new
  ws_in_profile work old >/dev/null
  pin_record work-gone "$FORK" "$HOME/dev/work"
  run "$REPO/bin/ct-profile" transfer work new
  [ "$status" -eq 0 ]
  [[ $output == *"work-gone (pinned) names conversation $FORK, which new does not hold"* ]]
  ! grep -q 'new-session -d -s claude-work-gone' "$TMUX_STUB_LOG"
}

@test "a fork started by hand in a terminal is left running, and the transfer says so" {
  "$REPO/bin/ct-profile" new old; signed_in old
  "$REPO/bin/ct-profile" new new; signed_in new
  key="$(ws_in_profile work old)"
  linked_transcript "$P/old/claude/projects/$key" "$FORK"
  sleep 300 & pid=$!
  proc_record "$P/old/claude" "$pid" "$FORK" "$HOME/dev/work" "" "work-82" "" waiting
  echo claude-work >> "$TMUX_STUB_SESSIONS"
  run "$REPO/bin/ct-profile" transfer work new
  kill -0 "$pid"; kill "$pid"
  [ "$status" -eq 0 ]
  [[ $output == *"started by hand in a terminal (pid $pid, conversation $FORK"*"is left running on old"* ]]
  [ ! -e "$HOME/.local/share/ct/sessions/work-82" ]
  ! grep -q 'new-session -d -s claude-work-82' "$TMUX_STUB_LOG"
}

@test "a fork in tmux whose record says it waits on a question holds the transfer off" {
  "$REPO/bin/ct-profile" new old; signed_in old
  "$REPO/bin/ct-profile" new new; signed_in new
  ws_in_profile work old >/dev/null
  sleep 300 & pid=$!
  proc_record "$P/old/claude" "$pid" "$FORK" "$HOME/dev/work" "mine:@4.%4" "" "" waiting
  run "$REPO/bin/ct-profile" transfer work new
  kill "$pid"
  [ "$status" -eq 3 ]
  grep -qx 'ct_profile=old' "$HOME/dev/work/.envrc"
}
