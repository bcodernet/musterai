# MusterAI

Shortcuts for spinning up teams of [Claude Code](https://claude.com/claude-code)
agents inside [herdr](https://herdr.dev), sized and specialized for whatever
you're working on. Not a CLI product — a thin layer of `just` recipes, agent
persona files, and team presets on top of two tools you already run.

```
muster team databricks-app-team     # orchestrator + react-developer + databricks-app-developer + tester-reviewer
muster team data-pipeline-team      # orchestrator + data-analyzer + data-engineer + sql-analytics-engineer
muster spawn data-engineer          # just one agent, on its own
muster teams                        # which teams are currently active, and their names
muster stop-team <team-name>        # close its herdr workspace, remove its worktrees
```

## How it works

- Each **role** (`agents/*.md`) is a normal Claude Code subagent file — YAML
  frontmatter (`name`, `description`, `model`, plus MusterAI-specific
  `worktree`/`permission-mode`/`allowed-tools` fields) and a system prompt.
  `install.sh` symlinks these into `~/.claude/agents/` so `claude --agent
  <role>` can find them from any project, on any machine this repo is
  installed on.
- Every team member is a genuinely separate `claude` process, launched with
  `claude --agent <role>` into its own **herdr** pane (`herdr agent start
  ... --kind claude`). `just team <preset>` puts the whole team in one herdr
  workspace, **tiled as panes** in a single tab (round-robin binary splits,
  alternating right/down) so you can see everyone at a glance — use `herdr
  pane zoom` to punch into any one agent full-size and zoom back out. A tab
  holds at most 6 panes before staying legible gets questionable; a bigger
  team overflows into additional tabs in the same workspace. `just spawn
  <role>` on its own opens a new single-pane workspace.
- Roles that write files (`builder`, `data-engineer`, `react-developer`,
  `databricks-app-developer`, `sql-analytics-engineer`, `devops-infra`,
  `docs-writer`) get their own **git worktree** on a `muster/<name>` branch,
  so parallel agents never fight over the same files, and launch with
  `--permission-mode acceptEdits` so they don't stall waiting for edit
  approval in a pane you're not watching (Bash and other tool calls still
  prompt normally). Read/advisory roles (`orchestrator`, `planner`,
  `data-analyzer`, `tester-reviewer`) work directly in the main checkout.
- `orchestrator` additionally gets `--allowed-tools "Bash(herdr *)"`, so it
  can dispatch to and monitor teammate panes itself (`herdr agent prompt
  <name> "<task>" --wait`) instead of just being a planning persona you drive
  by hand. It's your single point of contact for a team: `just team` adds
  one automatically to every team (preset or ad hoc) as the first agent
  unless one's already in the role list, so there's always a consistent
  answer to "who do I talk to." Pass `--no-orchestrator` to opt out for a
  lean pairing you intend to drive yourself. Communication is pull, not
  push: teammates don't message the orchestrator — it polls their herdr
  status (idle/working/blocked/done) via `--wait`, and only it (not
  teammates) has `herdr` access at all.
- Team state (which herdr workspace, which panes, which worktrees) is
  tracked in `~/.muster/teams/<team-name>.json` — `just teams` lists every
  team's name from these files (cross-checked against herdr, flagging any
  whose workspace was closed some other way as stale); `just teams <name>`
  shows one team's full agent/pane/worktree detail. That's also what
  `stop-team` reads to tear things down, and what it checks before removing
  a worktree
  with uncommitted or unmerged work.

## Classic herdr or the Herdr app

MusterAI drives either herdr front end with the same commands — no flag.
It follows **where you run `muster` from**:

1. `MUSTER_BACKEND=herdr|app`, if you set it.
2. Inside a classic herdr pane → classic herdr.
3. Inside a terminal in **Herdr.app** → the app.
4. A plain terminal (Terminal.app, iTerm, …) → whichever one is running. If
   both are, it stops and asks you to set `MUSTER_BACKEND`.

The two share no state (a classic workspace never shows up in the app, or
vice versa), so under the app backend:

- A team is an app **space**, not a herdr workspace. Each agent is started
  with `hc run` (herdr-core's CLI), the app adopts it into the space as a
  pane named after the agent, and `team` then moves it into the same split
  grid the classic backend builds (still at most 6 per tab, overflowing into
  more tabs). Zoom with the app's own zoom
  instead of `herdr pane zoom`.
- The window has to be open — `muster` refuses to start a team you can't see.
- `orchestrator` gets `Bash(hc *)` instead of `Bash(herdr *)`, plus
  `prompts/orchestrator.app.md` appended to its instructions, which maps
  every `herdr agent …` command it would use onto `hc` (`hc ls`,
  `hc send --wait`, `hc read`, …). Same pull/poll model; teammates still get
  no herdr/hc access.
- Each team remembers its backend in its state file (`"backend": "app"`), so
  `stop-team` and `teams` work on it from anywhere. `muster teams` shows a
  BACKEND column; app teams count as live while any of their agents is.

## Roles

| role | model | worktree | notes |
|---|---|---|---|
| `orchestrator` | opus | no | dispatches/monitors via herdr |
| `planner` | opus | no | plans, doesn't implement |
| `builder` | sonnet | yes | general implementation |
| `tester-reviewer` | haiku | no | verifies, doesn't fix |
| `data-analyzer` | sonnet | no | exploratory, read-only |
| `data-engineer` | opus | yes | pipelines, Databricks/Spark |
| `react-developer` | opus | yes | frontend |
| `databricks-app-developer` | opus | yes | Databricks Apps backend + integration (AppKit: Node.js/TS) |
| `sql-analytics-engineer` | sonnet | yes | warehouse SQL models, metrics |
| `devops-infra` | sonnet | yes | CI/CD, Asset Bundles, infra |
| `docs-writer` | haiku | yes | README/CONTEXT.md/ADRs |
| `react-native-developer` | opus | yes | React Native + Firebase (mobile) |
| `flask-developer` | sonnet | yes | Python Flask + MySQL |

## Reaching a shared understanding before you build

`orchestrator` and `planner` are both instructed to interview you before
committing to an approach for anything beyond a quick, unambiguous fix —
using a structured-interview skill (e.g. Matt Pocock's `grilling` skill,
if you have it installed) when one's available, plain back-and-forth
otherwise. Whichever of them you're talking to writes the result to
`MUSTER_BRIEF.md` at the project root, which becomes the shared source of
truth: `planner` reads it instead of re-deriving requirements, and
`orchestrator` dispatches against it. It's team scratch, not project
documentation — don't commit it (add it to the project's `.gitignore` if
it starts showing up in `git status`).

One mechanical detail worth knowing: `orchestrator`/`planner` both work
directly in the main checkout, so they both see this file — but
worktree-isolated teammates (`builder` and similar) work in a separate
directory and can't see it. `orchestrator` folds the relevant context
directly into what it dispatches to them rather than just pointing at the
file.

## Team presets

`teams/*.yaml` — `planner-builder-tester`, `databricks-app-team`,
`data-pipeline-team`, `full-stack-team`, `react-native-app-team`,
`flask-app-team`. `just team <name>` also accepts an ad hoc
comma-separated role list instead of a preset name (repeat a role for more
than one instance): `just team builder,builder,tester-reviewer`.

## Setup

Requires `claude`, `just`, `yq`, `jq`, `git` on PATH, plus classic `herdr`
and/or Herdr.app (its `hc` and `herdr-app` CLIs) — see above.

Claude has to trust the project folder before agents can start in it
(worktrees inherit that trust). If it doesn't yet, `muster` warns you: run
`claude` in the project once and accept the trust dialog.

```
just install
```

Symlinks `agents/*.md` into `~/.claude/agents/`, and adds a `muster()` shell
function to your `.zshrc`/`.bashrc` so the commands above work from inside
any project directory — not just this repo. Re-running is safe (idempotent).

At work (WSL, Claude Enterprise): `git clone` this repo, run `just install`
the same way. **One thing to verify there**: Claude Code's agent-discovery
priority puts org-managed settings above project/user `.claude/agents/`
definitions — if your Enterprise admin has managed agent settings configured,
they could shadow these role files. Check `claude doctor` or your org's
managed settings if a role doesn't behave as expected.

## Direct primitive

`spawn-agent`/`team`/`stop-team` in `bin/` are plain bash and can be run
without `just`/the `muster` wrapper if you want to script around them
directly. All three accept `--dry-run` (prints what would happen, including
the exact `herdr agent start` / `hc run` command, without launching a real `claude`
process).
