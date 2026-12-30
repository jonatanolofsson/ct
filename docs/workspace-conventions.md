# Multi-repo agent sessions — this directory is the workspace root

This directory is the root for parallel Claude Code sessions that each work across several repos at once. Each
session is a subdirectory here, holding a **full clone** of every repo it touches, isolated from other sessions.
This root is not a git repo itself.

## Layout
- `<session>/<repo>/` — one full clone per repo per session (e.g. `agent-a/myrepo/`). Independent `.git`;
  branch, commit, and push inside each clone independently. Don't edit another session's clones.
- `.env`, `.kubeconfig` (here, beside this file) — canonical operator credentials. What they contain is
  site-defined; the convention is only this: **always symlink both into every clone** — don't check whether a
  given repo needs them; the symlinks are harmless when unused and save a round-trip. Never copy, edit, commit,
  or print them.

## Add a repo to your workspace — you are already in it
An agent starts INSIDE its workspace (`<root>/<workspace>/`); a workspace holds as many repos as the work spans.
To add one, **execute this block in your shell** — do not print it as an answer. Every path is absolute, so it
runs from any directory. Fill in only `url`: the site section below lists each repo's full clone URL. If any
line fails, stop and fix that line; never fall back to a plain `git clone` or skip the remaining lines.

    ws="${CT_WORKSPACE:-$PWD}"               # your workspace dir (ct exports it; else: where you started)
    root="${WORKSPACE_ROOT:-${ws%/*}}"       # this root: .gitcache/, .env, .kubeconfig and this file
    url=<clone-url>                          # the full URL, as the site section lists it
    repo="${url##*/}"; repo="${repo%.git}"   # its directory and cache name: the URL's last segment
    git clone --reference-if-able "$root/.gitcache/$repo.git" "$url" "$ws/$repo"
    ln -s ../../.env        "$ws/$repo/.env"         # always both, even if the repo doesn't use them
    ln -s ../../.kubeconfig "$ws/$repo/.kubeconfig"
    git -C "$ws/$repo" config -f .gitmodules --get-regexp '\.path$' 2>/dev/null | while read -r _ path; do
      cache="$root/.gitcache/${path##*/}.git"            # each submodule against ITS OWN cache, if one exists
      if [ -d "$cache" ]; then git -C "$ws/$repo" submodule update --init --reference "$cache" -- "$path"
      else git -C "$ws/$repo" submodule update --init -- "$path"; fi
    done
    git -C "$ws/$repo" submodule update --init --recursive   # nested submodules, if any
    if [ -f "$ws/$repo/.envrc" ]; then (cd "$ws/$repo" && direnv allow); fi
    if [ -f "$ws/$repo/CLAUDE.md" ] && [ ! -e "$ws/$repo/AGENTS.md" ]; then   # for agents that read only AGENTS.md
      ln -s CLAUDE.md "$ws/$repo/AGENTS.md" && echo /AGENTS.md >> "$ws/$repo/.git/info/exclude"; fi

Then check it, and only then say it is done — a command that printed an error did not succeed:

    ls -la "$ws/$repo/.env" "$ws/$repo/.kubeconfig"   # both must resolve: no "No such file"
    cat "$ws/$repo/.git/objects/info/alternates"       # an absolute .gitcache path, if a cache existed
    ls -A "$ws"                                        # only your repos (+ your own files): nothing stray

`--reference-if-able` borrows objects from the cache when it exists and falls back to a plain clone when it does
not, so always use it. Never clone from, copy, or edit another workspace's clones.

## Make a new workspace — for a person, or when told to
    mkdir -p <root>/<workspace> && cd <root>/<workspace> && ct    # then add repos with the block above
    CT_PROFILE=<name> ct                                            # instead, to share a login profile (below)

`ct` with any other arguments starts an agent: they go to the agent unchanged. To learn ct, run `ct --help`
(also `ct-autostart --help`, `ct-profile --help`), which prints its usage and starts nothing.

Tear down = confirm each clone is clean and pushed (`git status`; nothing unpushed), then delete the session dir.
The canonical creds here are untouched — only the symlinks go. So is a profile in `.profiles/`: it outlives
any one workspace.

**One copy of a repo is enough, as a rule.** A `git worktree add` or `git clone` is refused while your workspace holds a
finished copy of that repo (everything in it is in main, nothing unsaved): use that one, or remove it first. When you do
need another, say why: `CT_COPY_REASON="<why>" git worktree add …`. The person reads the reasons in `.ct-copies.log` here.

## Shared object cache — clone with `--reference` so sessions don't each store the same objects
Every session cloning the same repos means N copies of identical git objects on disk. Bare **mirror caches**
under `.gitcache/` (beside this file) hold one shared copy; new clones borrow from them via git "alternates" and
store only their own new objects. Working tree, branches, commits, and push stay fully per-clone — only the
object store is shared, so this doesn't weaken the per-session isolation above.

The clone command is in the recipe above. Its two rules: **absolute** cache paths (a relative alternate is
resolved against `<repo>/.git/objects` and silently breaks if the clone moves), and submodules cloned *through*
their own caches rather than with `--recurse-submodules` on the clone, so shared submodules are deduplicated too.
Which caches exist is discoverable, not documented:  `ls .gitcache/`.

**The one rule that keeps borrowers safe: a cache is append-only.** Never delete a cache dir while any clone
references it, and never prune its objects — a borrowed object that vanishes corrupts every clone using it. The
caches are set `gc.auto=0` + `gc.pruneExpire=never` so they only grow. `.gitcache/` lives beside this file,
outside every session dir, so session teardown never touches it.

- Refresh a cache with new upstream history:  `git -C .gitcache/<repo>.git remote update`
- Build a cache for a new repo:  `git clone --mirror <url> .gitcache/<repo>.git && \`
  `git -C .gitcache/<repo>.git config gc.auto 0 && git -C .gitcache/<repo>.git config gc.pruneExpire never`
- Cut a clone loose from its cache (before archiving/moving it off this box):
  `git -C <clone> repack -a -d && rm <clone>/.git/objects/info/alternates`  (or clone with `--dissociate`).

## Your plan and scratch are yours — in your workspace, never shared
Every agent is independent, so its working files live in its OWN workspace, never in a directory that several
sessions share:

- **Plans** are written to `<workspace>/.claude/plans/`. `plansDirectory` in `~/.claude/settings.json` sets this
  (`.claude/plans`, resolved against the project root, which is the workspace, because ct starts the agent there).
  Before it, every session wrote plans into the one shared `~/.claude/plans/`. Two agents then took the same file
  for different work, each rewriting the other's, and the first plan's text was lost.
- **Edit only your own plan.** To change what another agent planned, message it. Never edit its file, not even to
  add a section about your own work.
- **Scratch files** go in `<workspace>/.scratch/`. Delete your own when you are finished with them. A file
  someone else deletes mid-use, or a directory a reboot wipes (`/tmp`), is lost work, not cleanup.
- **Delete scratch files with a plain `rm` and literal paths, as a command of its own**
  (`rm -f <workspace>/.scratch/x.json`). That runs without a prompt: ct registers `ct-scratch-guard`, a hook
  that allows a command when all it does is `rm` inside a workspace's `.scratch/`. Its allow is for the whole
  command, so it gives none when anything else rides along (`rm … && git push`, a pipe, a redirect to a file),
  or when it cannot check a path: a variable, a glob, `$(…)`, `sudo`. Those, and every other `rm`, it leaves to
  the normal decision (next section); the hook itself never asks.

## Nobody is there to approve: work so that nothing has to be
The person is usually away, and a call that waits for them can wait for hours. So the permission set-up ct
installs asks for nothing by rule. Every agent starts in **auto mode**, where a classifier reads each action
and settles it at once: routine work runs, and what destroys work, touches production or sends data outside the
trusted remotes is refused unless the person asked for exactly that. To keep it that way:

- **A refusal is an answer, not an obstacle.** When auto mode refuses an action, do not rephrase it to get it
  past, and do not ask the person to change mode. Carry on with what does not depend on it. Then tell the
  person, in one question: what was refused, why you need it, and the approval that would authorise it.
- **Ask with a question the person clicks.** A refusal names its rule in brackets (`[Production Deploy]`),
  and `claude auto-mode defaults --label "Production Deploy"` prints that rule with what the person's words
  must name (there: the production target). Ask with the `AskUserQuestion` tool: one question per action,
  naming the action, its target and why, and a first option whose description is the whole approval with
  every one of those specifics in it (`Yes: deploy api 1.4.2 to the prod cluster.`), then a "No". A
  selected option counts as the person's words, so they click instead of copying a line. Up to four
  actions go in one call, one question each. A general "go ahead" or "continue" clears nothing, and
  neither does an option that leaves out what the rule asks for. Where the tool is not offered (a
  headless or non-interactive run), write that sentence out on a line of its own instead. When the yes
  comes, issue the same call again, as a command of its own. The person can also approve it under
  `/permissions`, "Recently blocked" (`r`); that retry is checked again. Either way the session stays in
  auto mode: a change of mode to let one action through makes every command after it prompt.
- **Gather what needs the person.** If several steps will need their word, name them all in one message at the
  start, not one at each step.
- **If command after command prompts, the session has left auto mode.** Say so once and ask the person to
  switch back (shift+tab, or the mode picker), instead of having each command approved. The usual cause:
  someone changed mode to let one action through, and the mode stayed. ct brings a conversation left in
  accept-edits or manual mode back in the settings' `defaultMode` at its next start (`CT_KEEP_MODE=1` keeps it).
- **Write commands the classifier can read.** A delete names literal paths (`rm -rf <workspace>/.scratch/run1`),
  not a variable set in an earlier call or a pattern over a shared directory: the classifier cannot see what
  such a target expands to, and refuses. A destructive step is its own command, not a line inside a long script.
- **Do not add `ask` rules,** and do not allow a whole tool (`Bash(git *)`, an interpreter, a task runner) to
  quieten a prompt: an allow rule skips the classifier for everything it matches. When one kind of call is
  refused or prompted again and again, report the call and the reason given. The fix belongs in the auto-mode
  settings (`autoMode` in `~/.claude/settings.json`: what the site's remotes, clusters and registries are, and
  what is routine there), which a person reviews.

## OpenCode asks before any path outside your workspace
Auto mode, its classifier and the scratch guard are Claude Code's. OpenCode has none of them: inside your workspace
it asks for nothing, `rm` included, and outside it it asks for everything. A workspace is not a git repo, so to
OpenCode the workspace is the whole project. A tool that reads or edits a path outside it, or a bash command that
names one, waits for the person (`external_directory`), for the path's whole directory. Symlinks are followed
first, so a clone's `.env` counts as the root's. Most of these prompts here have been an agent's own mistake:

- **Run a command in a clone by setting the bash tool's `workdir` to it, not with `cd <clone> && …`.** OpenCode
  resolves a command's relative paths against `workdir` and ignores a `cd` inside the command. From the workspace,
  `cd repo && cat ../x` is checked as `<root>/x`: a path in no workspace, which asks for the whole root. The command
  then runs elsewhere than OpenCode checked.
- **Name paths absolutely, or relative to `workdir`.** Never use `../` to reach out of the workspace. A sibling
  clone is `<workspace>/<repo>`, not `../<repo>`.
- **What asks is meant to ask:** the root's `.env` and `.kubeconfig`, `.profiles/`, `~/.config/opencode`, and every
  other workspace. If you need one of them, say why, and the person answers the prompt. Nothing is allowed in
  config, deliberately. OpenCode allows or asks for a whole directory and cannot tell reading from writing, so
  allowing the root would also let every agent edit every other session's clones.

## Logins belong to a workspace or a profile — never the machine
No login is machine-global. Two workspaces may work as two different accounts, and a login under `~/.config` is
every agent's at once: one agent's `gcloud auth application-default login` silently changes whose identity every
other agent's tooling uses. So ct writes `<workspace>/.envrc` at a workspace's first launch, and starts the agent
through `direnv exec` on it. The file's `ct_profile=` line decides where gcloud keeps its whole state, accounts
and application-default credentials alike (`CLOUDSDK_CONFIG`):

- **Empty (the default):** the workspace's own, in `<workspace>/.config/gcloud`. Deleting the workspace deletes it.
- **A name:** a **profile** shared by every workspace that names it, in `.profiles/<name>/gcloud` beside this file.
  Sign in once and all of them use it, for example every workspace of one company. Tearing down one workspace
  keeps the profile. Choose it at the first launch with `CT_PROFILE=<name> ct`, or later with the recipe below.

Rules that keep it working:

- **Every repo's `.envrc` begins with `source_up_if_exists`.** `direnv exec <clone>` swaps out the environment
  direnv loaded before it, so a clone without that line drops the workspace's settings. gcloud then falls back to
  the machine's `~/.config/gcloud`, and nothing tells you. Missing in a repo you work in? Add it, as its first line.
- **Sign in only with `CLOUDSDK_CONFIG` pointing into your workspace or profile**: `gcloud auth login`, then
  `gcloud auth application-default login`. If `echo $CLOUDSDK_CONFIG` is empty, stop. Never sign in without it.
- **Go programs ignore `CLOUDSDK_CONFIG`**: OpenTofu's and Terraform's Google provider look for
  application-default credentials in `~/.config/gcloud` unless `GOOGLE_APPLICATION_CREDENTIALS` names the file.
  The `.envrc` ct writes since v0.8.1 sets it. An older one lacks it, so add it after the `CLOUDSDK_CONFIG` line:
  `export GOOGLE_APPLICATION_CREDENTIALS="$CLOUDSDK_CONFIG/application_default_credentials.json"`.
- **Any other tool that signs in works the same way**: its config-directory variable goes in the workspace
  `.envrc`, under `$logins`, so it follows the profile.
- **A workspace has no flake: every tool comes from the flake of the repo whose work needs it.** That is
  where it is versioned and shared, with CI and with everyone who clones the repo; run it through that
  repo's direnv (`direnv exec <clone> …`). A tool no repo provides yet goes into the flake of the repo that
  needs it, through that repo's own review. A flake outside a git repo is also a hazard: nix copies its
  whole folder into the store on every load that finds it changed, and at the workspace root that is every
  clone and virtualenv (one evening of it made 66 copies and filled a 99 GB disk). The `.envrc` ct writes
  loads no flake; ct removes the older flake lines itself, in an `.envrc` direnv allows, and names any
  workspace flake it finds left behind.
- **The agent's own environment is fixed when it starts.** After editing the workspace `.envrc`, run
  `direnv allow <workspace>`. Until the agent is restarted (the site section says how), run commands through
  `direnv exec <clone> …` from a clone, which reads the edited file. A blocked `.envrc` makes ct start the agent
  *without* it, with a warning.
- **OpenCode** runs every workspace's tools in its one shared server, so they don't get the workspace's
  environment. A command run as `direnv exec <clone> …` still does.

### Claude Code follows the profile too
A profile also holds a whole Claude Code identity in `.profiles/<name>/claude`: its login or the backend it calls,
its settings, transcripts and memory. The workspace `.envrc` exports `CLAUDE_CONFIG_DIR` there when `ct_profile=`
is set (an older `.envrc` lacks the line: add `if [[ -n $ct_profile ]]; then export
CLAUDE_CONFIG_DIR="$logins/claude"; fi` after the gcloud lines). Without a profile, Claude keeps the machine's
`~/.claude`, as before. ct and ct-autostart look for a workspace's conversations in the same place.

    ct-profile new <name>                     # a claude.ai subscription: sign it in once (`claude auth login`)
    ct-profile new <name> gateway             # the site's gateway, from $CT_GATEWAY_SETTINGS: no login
    ct-profile transfer <workspace> <name>    # move the workspace's agent onto it, conversations and all

A new profile starts from the machine's `~/.claude/settings.json` (hooks, permissions, `plansDirectory`) and links
its skills, agents, commands and plugins; it never copies a login.

**`transfer` moves an agent, in one step.** It stops the agent (and says "mid-turn, try again" rather than stop
one that is working), brings its conversations, memory, attached files and `/rewind` checkpoints along, points the
workspace's `.envrc` at the profile, and starts the agent again. The workspace may come from the machine's
`~/.claude` or from another profile. Only Claude moves: every other login the `.envrc` sets (gcloud and the rest)
stays where it was, pinned in a marked block, and the old `.envrc` is kept in `.profiles/.transfer-backups/`. The
conversations stay where they were too, until the person is sure.

**A workspace's forks move with it.** Its pinned sessions (`CT_SESSION_ID` + `CT_NAME`), and every `claude` running
in tmux in the workspace or one of its worktrees that ct did not start (found in Claude Code's own record of its
processes), are stopped with the agent, copied with their conversations, and started again on the profile. A fork
ct did not know is pinned on the way, under the name Claude shows for it, so `ct-autostart` keeps it running from
then on. A pinned record follows its conversation to the new id a relink gives it. If any of them is mid-turn, or
waiting on a question, the transfer waits for it like for the agent. A `claude` started by hand in a terminal,
outside tmux, is the person's: it is left running on the old profile, and the transfer names it.

**Remote Control belongs to a claude.ai account.** A conversation records the account it ran under, and when it
resumes under another one Claude Code takes that as "this conversation names another sign-in": the remote session
opens without its history or its name, on every later start too, and `/rename` does not reach it. Four kinds of
row carry the old account: `bridge-session` (the remote session it was linked to), `session-owner` (its account
and organization), the `credential_org` attachments (the organization each turn was sent with) and the
`compact_boundary` rows of a conversation that has been compacted (`preCompactOrganizations`), in the main
transcript and in its subagents' transcripts alike. So a transfer to a profile with a login of its own **relinks**
each conversation: it is copied under a new id, without the first two kinds of row and with every organization
naming the profile's own. It then comes up as a new remote session with its whole history and its name, under that
account; the old remote sessions stay under the old account, to archive there. That is why the profile must be
**signed in first** (`CLAUDE_CONFIG_DIR=<root>/.profiles/<name>/claude claude auth login`, which prints a link to
open): `transfer` refuses a subscription profile without a login. Transfer only between one person's own accounts:
relinking hands a conversation's whole history to the target account.

**A long conversation comes up empty all the same.** Before Claude Code back-fills a new remote session it scans
the transcript for another account's rows, and it stops after 100 000 lines. A longer transcript has its history
withheld, with no message saying so. Most of the length is bookkeeping, and relinking leaves out what Claude Code
itself leaves out of a transcript it copies, never a message: the per-request records and queue operations, which
it ignores on load (all but the newest request of the main thread, which ct reads to resume on the same model and
effort), and all but the newest of the rows it writes again on every turn (the title, the agent name, the mode, the
last prompt). One conversation of 16 000 lines became 9 000, its messages byte for byte the same. A conversation
long with real turns stays long, though: compacting it only appends a summary, and the turns before it stay in the
file. So a copy still over the limit keeps what Claude Code carries on from, the newest compaction, the messages it
preserved and everything after, and the original keeps the turns before it. If even that is not enough, the
transfer leaves out its file checkpoints too, and says so: `/rewind` then cannot restore files edited before the
transfer. The back-fill itself is capped by Claude Code at the last 200 events.

**ct does the same at every start, not only at a move.** A conversation goes on growing after a transfer, and each
resume opens a new remote session. So before ct resumes a conversation of `CT_TRIM_AT` lines or more (90 000 by
default, `0` never), it resumes a shorter copy under a new id (`ct-profile trim`), and keeps the original beside it
as `<id>.jsonl.pre-trim-<time>`. A pin under the workspace's own name follows it to the new id. A session
pinned under another name (`CT_SESSION_ID`) is resumed as it is.

**Files the agent sent you come along.** A file sent with `SendUserFile` is stored in the claude.ai account that
was signed in, and another account cannot open it: the new remote session would say "Image unavailable". So a
relinking transfer uploads each one again with the new profile's login, from disk when its recorded hash says it is
unchanged, else downloaded with the old profile's login, and the copied conversation names the new upload. It uses
the routes Claude Code itself uses, which are no public interface and may change. A file that cannot be brought
(the old login has expired, the account no longer has it) never stops a transfer: its old id stays, and the
transfer names it. `CT_TRANSFER_FILES_WAIT` (300) is how many seconds into a transfer it stops trying further files.

**A gateway profile has no Remote Control.** Claude Code offers Remote Control only through `api.anthropic.com`,
so an agent on a gateway profile is reached in its terminal, or through an agent that is on Remote Control. Its
conversations are copied as they are, without relinking.

**When a subscription runs out of usage, its agents can move to another** with `ct-profile transfer`. A site that
runs several subscriptions gives each a **profile manager**, an agent in `<profile>-manager-<host>` made by
`ct-manager init <profile>` (`HOST` in `managers.conf` names the host; without it, `<profile>-manager`). It watches for a subscription that runs out and tells the person, or moves agents itself for a
pair the person has armed. Its brief is `docs/profile-managers.md`; the site's policy (order, who may run where,
groups that move together across hosts, which subscription the CI review bills) is
`<root>/.profiles/managers.conf`. When that CI subscription runs out, the manager asks the person whether CI moves
too; `ct-manager ci` moves the token into every repo with one sign-in.

### Check or set your workspace's profile — you can do this yourself
Which profile is a question of **identity**: workspaces that work as the same accounts (one company, one person's
private work) share a profile, and anything else gets its own. Joining a profile hands this workspace every login
in it, so if the person has not said which one, ask. Don't guess from a name. To check:

    ws="${CT_WORKSPACE:-$PWD}"; root="${WORKSPACE_ROOT:-${ws%/*}}"
    grep '^ct_profile=' "$ws/.envrc"                                     # empty: the workspace's own logins
    (cd "$ws" && direnv exec . sh -c 'echo "$CLOUDSDK_CONFIG"')          # where gcloud actually looks
    ls "$root/.profiles/"                                                # the profiles that exist
    grep -l '^ct_profile=<name>$' "$root"/*/.envrc                       # who shares <name>

To set it, **execute this block**. It brings the logins this workspace already has along, so nobody signs in
again, and it never merges two sets of logins:

    ws="${CT_WORKSPACE:-$PWD}"; root="${WORKSPACE_ROOT:-${ws%/*}}"
    profile=<name>                                       # [a-z0-9-]; agreed with the person
    (umask 077 && mkdir -p "$root/.profiles/$profile")
    if [ -d "$ws/.config/gcloud" ]; then                 # logins of the workspace's own
      if [ -e "$root/.profiles/$profile/gcloud" ]; then echo "profile has logins: use them, keep yours aside"
      else mv "$ws/.config/gcloud" "$root/.profiles/$profile/gcloud"; fi
    fi
    sed -i "s/^ct_profile=.*/ct_profile=$profile/" "$ws/.envrc" && direnv allow "$ws"
    (cd "$ws" && direnv exec . sh -c 'echo "$CLOUDSDK_CONFIG"; gcloud auth list')   # the profile's dir and accounts

**Logins still in the machine's `~/.config/gcloud`**, from before this convention, can be brought into a profile
the same way, without anyone signing in again. Do it only after `CLOUDSDK_CONFIG=~/.config/gcloud gcloud auth list`
shows nothing but that profile's accounts. **Copy** (`cp -a`), don't move, while other agents still read the
machine's copy. Delete the machine's copy once no workspace depends on it, and only with the person's go-ahead.
Never delete a profile that any workspace still names.

## Sessions share remotes — sync, don't clobber
Clones are isolated; **the remotes are not**. Another session is very likely pushing to the same `main` while
you work. Therefore, in every clone you touch:

- **`git pull --rebase` when you start a work unit, and again before you push.** A rejected push means someone
  landed work you don't have — rebase onto it, re-run the repo's checks, push. Never `--force` a shared branch:
  `main`, or any branch another session pushes to.
- **Your own PR branch, which only you push to, you may rewrite.** After rebasing it onto `main`, push it with
  `git push --force-with-lease --force-if-includes` (never plain `--force`). The lease refuses if the branch moved
  since your last fetch; `--force-if-includes` refuses if that fetch brought commits your branch never held, which
  the lease alone would overwrite. A repo whose merge gate wants a branch current with `main` depends on this; the
  alternative, a new branch and PR for every rebase, throws the PR's review history away.
- **Update submodules after every pull / rebase / checkout**: `git submodule update --init --recursive`.
  Git does *not* move submodules for you. After a pull your submodule working tree still points at the OLD
  commit, so the next `git add -A` records that stale pointer and silently reverts whoever bumped it. This is
  not theoretical: it has caused a production outage where new app code ran against old framework code —
  builds clean, starts clean, then errors on every message, with the health UI still green.
- Prefer explicit `git add <paths>` over `git add -A` in a repo with submodules.
- **Before you build or deploy an image, verify the tree you built is the tree you meant** — images come from
  the working tree, not from `origin/main`. Check `git ls-tree HEAD <submodule>` and `git status -sb`.
- **Floating image tags (`deployment-latest`) mean the last builder wins.** If a deployed pod misbehaves in a
  way your code shouldn't, compare the running image digest against the one you built before debugging your
  own logic.

Repo templates can enforce the first two mechanically (e.g. an `.envrc` setting `submodule.recurse=true` +
`fetch.recurseSubmodules=on-demand`, and a pre-push gate failing a backwards submodule pointer move — see
github.com/jonatanolofsson/ruskin for one such setup).
