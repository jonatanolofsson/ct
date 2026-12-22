#!/usr/bin/env bats
# ct-copy-guard: another copy of a repository is refused while the workspace holds a finished one.
# It judges by content, it says how to go on, and where it cannot tell it says nothing.

setup() {
  export HOME="$BATS_TEST_TMPDIR/home"; mkdir -p "$HOME"
  git config --global user.email t@example.com; git config --global user.name t
  git config --global init.defaultBranch main; git config --global advice.detachedHead false
  ROOT="$BATS_TEST_TMPDIR/dev"; WS="$ROOT/ws1"; mkdir -p "$WS"
  ORIGIN="$BATS_TEST_TMPDIR/remote/acme/big.git"; mkdir -p "${ORIGIN%/*}"
  git init -q --bare "$ORIGIN"
  git clone -q "$ORIGIN" "$WS/big" 2>/dev/null
  save "$WS/big" one; git -C "$WS/big" push -q origin main
  GUARD="$BATS_TEST_DIRNAME/../bin/ct-copy-guard"
}

save() { echo "$2" > "$1/$2"; git -C "$1" add "$2"; git -C "$1" commit -q -m "$2"; }
copy() { git -C "$WS/big" worktree add -q -b "$1" "${2:-$WS/big-$1}" origin/main; }
land() {  # what is in the copy reaches main as a merge queue brings it: rebased, so under another hash
  save "$WS/big" "before-$1"; git -C "$WS/big" cherry-pick "$1" >/dev/null; git -C "$WS/big" push -q origin main
}
idle() { touch -d '3 days ago' "$WS/big/.git/worktrees/${1:-big-a}"/{HEAD,index,logs/HEAD}; }

ask() {  # ask <command> [cwd] -> the refusal, or nothing
  perl -MJSON::PP -e 'print encode_json({tool_name=>"Bash",cwd=>$ARGV[1],tool_input=>{command=>$ARGV[0]}})' "$1" "${2:-$WS/big}" \
    | "$GUARD" "$ROOT" \
    | perl -MJSON::PP -0777 -ne 'next unless length; my $o = decode_json($_)->{hookSpecificOutput}; print "$o->{permissionDecision}: $o->{permissionDecisionReason}\n"'
}
refused() { run ask "$@"; [[ $status -eq 0 && $output == "deny: "* ]] || { echo "not refused: $1 -> $output"; return 1; }; }
runs() { run ask "$@"; [[ $status -eq 0 && -z $output ]] || { echo "not let through: $1 -> $output"; return 1; }; }

@test "a worktree is refused while a finished one is there, and the refusal names it and the way on" {
  copy a; save "$WS/big-a" work; land a
  refused "git worktree add -b b ../big-b origin/main"
  [[ $output == *"$WS/big-a (branch a)"* ]]
  [[ $output == *'CT_COPY_REASON="<why, in some words>" git worktree add'* ]]
  [[ $output != *"$WS/big ("* ]]                      # never the repository itself
}

@test "a copy with work in it is no reason to refuse" {
  copy a; save "$WS/big-a" work
  runs "git worktree add -b b ../big-b origin/main"     # not in main
  land a; echo more > "$WS/big-a/new"
  runs "git worktree add -b b ../big-b origin/main"     # in main, but a file is unsaved
  rm "$WS/big-a/new"
  refused "git worktree add -b b ../big-b origin/main"
}

@test "a copy without a commit of its own counts only after a day without use" {
  copy a
  runs "git worktree add -b b ../big-b origin/main"
  idle
  refused "git worktree add -b b ../big-b origin/main"
  touch "$WS/big-a/one"; git -C "$WS/big-a" status --porcelain >/dev/null   # a plain status rewrites the index
  (( $(perl -e 'print time - (stat shift)[9]' "$WS/big/.git/worktrees/big-a/index") < 60 ))
  refused "git worktree add -b b ../big-b origin/main"   # and that is no use of the copy
  git -C "$WS/big" worktree lock "$WS/big-a"
  runs "git worktree add -b b ../big-b origin/main"     # locked: someone keeps it on purpose
}

@test "a reason in the command lets it through, and is kept where the person reads it" {
  copy a; save "$WS/big-a" work; land a
  runs 'CT_COPY_REASON="two builds side by side" git worktree add -b b ../big-b origin/main'
  [[ $(cut -f2,3 "$ROOT/.ct-copies.log") == $'ws1\ttwo builds side by side' ]]
  [[ $(cut -f1 "$ROOT/.ct-copies.log") =~ ^[0-9-]{10}\ [0-9:]{8}\ [+-][0-9]{4}$ ]]
  runs 'export CT_COPY_REASON="two builds side by side"; git worktree add -b b ../big-b origin/main'
  refused 'CT_COPY_REASON="yes" git worktree add -b b ../big-b origin/main'
  refused 'CT_COPY_REASON= git worktree add -b b ../big-b origin/main'
  [[ $(wc -l < "$ROOT/.ct-copies.log") -eq 2 ]]
}

@test "a reason is kept only when there was something to refuse" {
  runs 'CT_COPY_REASON="two builds side by side" git worktree add -b b ../big-b origin/main'
  [ ! -e "$ROOT/.ct-copies.log" ]
}

@test "a second clone is refused while the first is finished, whatever address it is cloned from" {
  refused "git clone $ORIGIN $WS/again" "$WS"
  [[ $output == *"$WS/big (branch main)"* ]]
  refused "git clone -q --depth 1 git@example.com:acme/big.git" "$WS"
  runs "git clone git@example.com:other/big.git" "$WS"
  save "$WS/big" unpushed
  runs "git clone $ORIGIN $WS/again" "$WS"
}

@test "the ways agents write it are all read" {
  copy a; save "$WS/big-a" work; land a
  refused "cd $WS/big && git fetch -q; git worktree add -q --detach $WS/.scratch/x origin/main 2>&1 | tail -1" "$ROOT"
  refused "git -C $WS/big worktree add $WS/.worktrees/x" "$ROOT"
  refused "direnv exec . git worktree add ../x"
  refused "for n in 1 2; do git worktree add -q -b b\$n $WS/.worktrees/b\$n origin/main; done"
  refused "ws=$WS; repo=big
git -C \"\$ws/\$repo\" worktree add \"\$ws/x\"" "$ROOT"
  refused 'ws="${NOT_SET:-'"$WS"'}"; url='"$ORIGIN"'; repo="${url##*/}"; repo="${repo%.git}"
git clone --reference-if-able "/nowhere/$repo.git" "$url" "$ws/${repo}2"' "$WS"
}

@test "what makes no copy in the workspace runs" {
  copy a; save "$WS/big-a" work; land a
  runs "git worktree add $BATS_TEST_TMPDIR/elsewhere origin/main"
  runs "git worktree list; git worktree remove ../big-a"
  runs "git commit -m 'never run git worktree add ../x'"
  runs "cat > note <<'E'
git worktree add ../x
E"
  runs "echo git worktree add ../x"
}

@test "where it cannot tell, it says nothing" {
  copy a; save "$WS/big-a" work; land a
  runs 'git worktree add "$(mktemp -d)/x"'
  runs 'git -C "$somewhere" worktree add ../x'
  runs "git worktree add ../x" "$BATS_TEST_TMPDIR"      # not a repository
  git -C "$WS/big" update-ref -d refs/remotes/origin/main
  runs "git worktree add ../x"                          # no main to compare with
  run "$GUARD" "$ROOT" <<<"not json"; [[ $status -eq 0 && -z $output ]]
  run "$GUARD" <<<"{}"; [[ $status -eq 0 && -z $output ]]
}
