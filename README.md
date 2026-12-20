# ct

tmux'd coding-agent sessions (Claude Code, OpenCode) that survive container restarts.

One agent session per workspace and agent kind, named after the workspace. The sessions live in tmux, so
they outlive terminals, editor reloads and extension hosts, and `ct-autostart` brings them back by
themselves after a reboot. ct ships with an independent-checkouts workspace convention for running many
agents in parallel against shared remotes.

## Usage

    cd ~/dev/<workspace>            # or anywhere inside it
    ct                              # Claude Code: start, or reattach if running
    CT_AGENT=opencode ct            # OpenCode, in its own session beside Claude, on the shared server
    CT_DETACH=1 ct                  # start without attaching (scripts, boot)
    CT_FRESH=1 ct                   # a new conversation instead of resuming

    ct --help                       # ct's usage; starts nothing (also ct-autostart, ct-profile)

Settings are environment variables, never flags. Every argument is forwarded to the agent untouched, except
`-h`/`--help` before a `--`, which prints ct's own usage instead of starting a session (`ct -- --help` passes it on).

| Variable | Meaning |
|---|---|
| `CT_AGENT` | `claude` (default) or `opencode` |
| `CT_DETACH` | start the session and return instead of attaching |
| `CT_FRESH` | don't resume the workspace's last conversation |
| `CT_AGENT_FORGET` | with `CT_AGENT`: stop `ct-autostart` from starting that agent in this workspace |
| `CT_OPENCODE_SERVER_PORT` | loopback port of the one OpenCode server (default 4096) |
| `CT_OPENCODE_SERVER_WAIT` | seconds to wait for that server to answer (default 60) |
| `CT_OPENCODE_WEB` | URL printed for the OpenCode web UI; `{port}` is replaced by the server's port |
| `CT_WORKSPACE_ROOT` | a single workspace root instead of `~/dev` and `~/workspaces` |
| `CT_PROFILE` | at a workspace's first launch: share the named login profile (see below) instead of its own logins |
| `CT_GATEWAY_SETTINGS` | for `ct-profile new <name> gateway`: the site's Claude settings for its gateway (a JSON file merged into the profile's) |
| `CT_SESSION_ID` + `CT_NAME` | pin one claude conversation by id, run from its own directory (see below) |
| `CT_WAKE` | `0`: ct-autostart wakes nobody with a message (see below) |
| `CT_AUTOSTART_LOGIN_RETRY` | seconds ct-autostart waits between tries of a failing Claude login at start (default `30 60 120 300 600 900`); while it fails, `~/.ct-login-needed` says what to do, and `--loop` restarts the agents that started without it once it works |
| `CT_KEEP_MODE` | resume a conversation in the permission mode it was left in, even accept-edits or manual (see below) |
| `CT_KEEP_MODEL` | resume a conversation on the model and effort Claude picks, not the ones it last ran with |
| `CT_NO_REPO_SKILLS` | don't load the skills, commands and subagents of the repos in the workspace (see below) |

ct also *exports* two variables into every agent it starts, so the workspace conventions' "Add a repo"
recipe runs as written: `CT_WORKSPACE` (the agent's workspace) and `WORKSPACE_ROOT` (the root holding
`.gitcache/`, `.env` and `.kubeconfig`). A pinned session gets the workspace that holds its directory.

### A repo's skills load, though the agent starts above the repo

Claude Code loads `.claude/skills`, `.claude/commands` and `.claude/agents` from the directory it starts in and
those above it. ct starts it at the workspace root, above the repos, so it adds every first-level directory of the
workspace, where the repos are checked out, with `--add-dir`, at every start. Linked worktrees are left out.

- **Names.** Where two repos have a skill of the same name, the repo that the workspace is named after keeps the
  plain name, and the other's is prefixed with its repo (`/ruskin:req`).
- **Trust.** Claude asks at every start about an added repo it has no trust recorded for, and an agent started
  detached would wait there. So once you have trusted a workspace, ct records the same trust for the repos checked
  out in it: their skills, commands and subagents can run commands. Keep a repository you have not read out of the
  first level (in `.scratch/`, say).
- **Room.** Claude gives the list of skills 1% of the model's context, and shortens the descriptions to fit. With 6
  directories that hold the same 11 skills, the part that says when to use a skill was cut off; with 40, all but a
  few words (claude 2.1.353). That is why worktrees are left out; a second clone of a repo costs the same.
- **What it does not load.** A repo's hooks, settings and `.mcp.json`: Claude takes those from the start directory
  alone. A repo added while the agent runs is loaded at the next start; until then, `/add-dir <clone>` does it.

### Permissions: nothing asks by rule

The settings ct seeds (`templates/claude-settings.json`) start every agent in Claude Code's auto mode and hold
no `ask` rule. In auto mode a classifier settles each action at once: routine work runs, and what destroys
work, touches production or leaves the trusted remotes is refused unless the person asked for exactly that. An
`ask` rule prompts where the classifier would have decided, and the person is rarely there. Measured over four
weeks on one machine with nineteen agents: 1898 permission prompts, 5 of them refused.

- **Where they came from.** 1308 were raised in auto mode, nearly all by `ask` rules and by a hook that asked. 568
  came from sessions that had been switched to accept-edits or manual mode to let one action through and then
  stayed there, where half of all calls prompt.
- **What ct does about the first.** `install.sh` retires the ask rules a template shipped
  (`templates/retired-ask-rules.txt`) from an existing `settings.json`, once, and says how many went. It keeps
  the rules the owner added, and any they add afterwards. `ct-scratch-guard` stays silent where it used to ask.
- **What ct does about the second.** A conversation left in accept-edits or manual mode is resumed in the
  settings' `permissions.defaultMode`. Plan mode is kept, and so is the caller's own `--permission-mode`.
  The conventions tell agents what to do when auto mode refuses: ask with a question prompt whose yes
  option names the action and everything the refusing rule wants named, so the person clicks instead of
  typing, and never ask for a change of mode. A selected option lifts the refusal like a typed reply
  (tried on Claude Code 2.1.319: a remote branch deletion refused twice went through after one click).
- **What is still refused.** Over thirty days on that machine the classifier let 48,048 actions through and
  refused 81, under three a day. Most were what a person should decide: writes into live systems,
  permission grants, deploys, a flag that skips a review. A refusal costs little by itself. What cost was the
  answer to it: the person switched the session out of auto mode to let the one action through, and the
  forty minutes it stayed there raised 54 prompts. A reply that names the action lifts an ordinary refusal
  with the session still in auto mode, so the agent writes that reply out, with what the refusing rule says
  it must name (`claude auto-mode defaults --label "<rule>"`).
- **What ct tells the classifier.** Refusals that were wrong came in few kinds, and a kind is fixed by saying
  what is true of the place. ct says what is true of a workspace: what it is, that its `.scratch/` is the
  agent's to clean, and that an unpushed commit in the agent's own clone is the agent's to amend, also when
  a long conversation no longer shows the `git commit` that made it.
- **What a site adds.** `autoMode.environment` in the same file describes the site to the classifier: its
  organisation, source-control hosts, clusters, registries, what counts as production. ct owns only the
  entries labelled `(ct)`, which describe the workspace layout, and leaves every other entry alone. See
  [bootstrap integration](docs/bootstrap-integration.md).

Taking ask rules away must not hand the decision to nobody, so three things go with it:

- **Every shell command reaches the classifier** (`autoMode.classifyAllShell`, set where the key is absent).
  By default an allow rule settles a command before the classifier runs, in auto mode too, and
  `Bash(direnv exec *)`, one "don't ask again" away, allows `direnv exec . kubectl delete …` unseen. Six of
  nineteen workspaces held that rule.
- **An ask rule that guards an allow rule of the owner's is kept.** With `Bash(git *)` in the same file, the
  template's ask rule was what stopped `git push --force` outside auto mode. The installer keeps such a rule
  and names the allow rule, for the owner to drop one or the other.
- **The scratch guard allows a whole command or nothing.** A hook's allow covers the entire Bash call, so
  `rm <scratch file> && git push --force` gets none.

- **Another copy of a repository needs a reason while a finished one is there.** `ct-copy-guard`, a hook beside
  the scratch guard, refuses a `git worktree add` or `git clone` in a workspace that still holds a copy whose
  work is all in main and which has nothing unsaved. It names that copy. One workspace held 42 worktrees of a
  repository, 32 of them finished. `CT_COPY_REASON="<why>" git worktree add …` lets the command through, and the
  reason is kept in `.ct-copies.log` at the workspace root. Where the guard cannot tell, it stays silent.

Outside auto mode Claude Code prompts for every command no allow rule covers, with or without ask rules. In
bypass mode nothing asks at all: the ask rules were the one guard there, and ct does not set that mode up.

### The workspace's environment: logins belong to a workspace or a profile

At a workspace's first launch ct writes `<workspace>/.envrc` (never overwriting one that exists) and starts
the agent through `direnv exec` on it. The file sets `CLOUDSDK_CONFIG`, so gcloud logins and
application-default credentials belong to that workspace, or, with `CT_PROFILE=<name>`, to a profile in
`<root>/.profiles/<name>/` that every workspace naming it shares. Never to the machine. Each repo's
`.envrc` inherits it with `source_up_if_exists`. A blocked `.envrc` makes ct warn and start the agent without
it, rather than not at all. See the conventions, "Logins belong to a workspace or a profile".

A profile also carries a Claude Code identity: the `.envrc` points `CLAUDE_CONFIG_DIR` at
`<root>/.profiles/<name>/claude`, so a profile has its own claude.ai login or its own backend, settings and
conversations, and ct resumes from there. `ct-profile new <name> [subscription|gateway]` sets one up, and
`ct-profile transfer <workspace> <profile>` moves a workspace's agent onto it: stops it, brings its conversations
along (relinked to a subscription profile's own account, so Remote Control shows their history there), points the
workspace at the profile with every other login pinned where it was, and starts it again, with its forks: its
pinned sessions and any `claude` running in tmux in the workspace that ct did not start, which it pins on the way.
One started by hand in a terminal is left running, and named. A gateway profile runs
Claude through the site's gateway, and has no Remote Control: Claude Code offers that only through
`api.anthropic.com`.

Several subscriptions: a profile manager transfers agents onto another one when theirs runs out of usage. `ct-manager init <profile>` makes that profile's
manager (`<profile>-manager-<host>`, the host from `HOST` in `managers.conf`), an agent that watches for a subscription running out (`ct-manager watch`, `ct-manager status`) and moves
agents on the person's word, or by itself for pairs they armed. When the subscription a CI review bills runs out
(`CI_PROFILE`), it asks whether CI moves too, and `ct-manager ci login`/`ci set` move its token into every repo
(`CI_SECRETS`) with one sign-in. Policy: `<root>/.profiles/managers.conf`; the manager's brief:
`docs/profile-managers.md`.

### One OpenCode server, one terminal per workspace

ct runs ONE OpenCode server per machine, `opencode serve` on a loopback port (`CT_OPENCODE_SERVER_PORT`,
default 4096), in its own tmux session `ct-opencode-server`. It starts the server on first use, restarts
it if it exits, and waits for it to answer. Each workspace's OpenCode session is a terminal attached to
that server for its own directory:

    opencode attach http://127.0.0.1:4096 --dir <workspace> --session <id>

ct resumes the workspace's most recent session by id, asking the server for that directory's sessions.
(`--continue` would pick the most recent session of any workspace.) A resumed agent's wake message
goes into its session through the server's API, before the terminal attaches.

One server means one address for every workspace: its web UI lists them all. A site points a browser at
it through an authenticating proxy that runs in the same machine, and prints that address by setting
`CT_OPENCODE_WEB`. The server binds to loopback only, so it is never reachable from the network directly.

Two consequences:
- A server restart drops every attached terminal at once. ct-autostart's next pass brings them back.
- The agents' shells run in their workspace directory but do not carry `CT_WORKSPACE`; the conventions'
  recipe falls back to the current directory, which is the same thing.

Before 0.7.0 each workspace's terminal was its own server, on its own port (4100–4199). A session started
that way keeps running until it exits; the next start uses the shared server.

OpenCode reads `AGENTS.md` and falls back to `CLAUDE.md`, searching upward from where it starts (the
workspace root). The workspace-root `CLAUDE.md` that ct maintains therefore reaches it too. Unlike Claude,
OpenCode loads only the **first** file it finds.

### After a restart, agents are told what happened

When `ct-autostart` brings back a conversation, its first message says what happened. Either the machine
restarted, or the session ended while the machine was up. It gives the time and the agent's last
activity, and says that background shells, watchers and port-forwards are gone. It asks the agent to
check its work in flight, tell you where it stands in a line or two, and continue only work you had
already approved. A fresh session gets no message, and neither does a session you start with `ct`
yourself.

- Turn it off with `CT_WAKE=0` in ct-autostart's environment.
- Replace the text with `~/.config/ct/wake.md`, using the placeholders `{event}`, `{time}` and `{gap}`.

### Pinned sessions: a second conversation that should survive restarts

A workspace has one claude agent. A second conversation that belongs with it (a fork, or an agent
working in a worktree) has no slot, so a restart ends it and nothing brings it back. Pin it from the
directory it was started in:

    cd ~/dev/agent-llm/edgelab-root/.claude/worktrees/aws-bedrock
    CT_SESSION_ID=60c1e059-… CT_NAME=agent-llm-fork ct

ct resumes exactly that conversation as `claude-agent-llm-fork` and records it in
`~/.local/share/ct/sessions/`. From then on `ct-autostart` revives it, health-checks it and wakes it
like a workspace agent. `CT_AGENT_FORGET=1`, with the same two variables, unpins it.

Claude keys a conversation on its directory, so ct refuses to pin from anywhere else. A `--resume`
from the wrong directory would silently start an empty conversation.

The workspace agent never resumes a conversation pinned under another name, so no conversation runs
twice. A pin under the workspace's own name, made from the workspace root, says which conversation
the workspace agent resumes, instead of the newest. Use it when the newest belongs to a fork.
`CT_FRESH=1` drops that pin.

## Docs

- [Integrating ct into a container/pod bootstrap](docs/bootstrap-integration.md), including autostart
- [Restore runbook](docs/restore-runbook.md)
- [Workspace conventions](docs/workspace-conventions.md): the block ct maintains in the workspace `CLAUDE.md`
