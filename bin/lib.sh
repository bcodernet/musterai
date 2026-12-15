#!/usr/bin/env bash
# lib.sh — shared helpers for MusterAI's bin/ scripts.
# Sourced by spawn-agent, team, and stop-team. Expects MUSTER_HOME to already be set.

muster_log() { echo "muster: $*" >&2; }

muster_die() {
  echo "muster: $*" >&2
  exit 1
}

# muster_agent_name <team> <suffix>
# Builds a herdr-safe agent name: "<team>-<suffix>" (suffix is a role, or
# role-N for a repeated role). herdr agent names must be lowercase
# [a-z0-9_-], 1-32 characters — team names are user-typed (e.g.
# "WeightLossTracking") and not held to that, so this sanitizes
# defensively regardless of casing/punctuation, and caps at 32 characters
# by truncating the team portion and appending a short checksum of the
# *full* original name, so two long team names sharing a prefix still
# can't collide after truncation.
muster_agent_name() {
  local team suffix
  team="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | tr -c 'a-z0-9_-' '-')"
  suffix="$(printf '%s' "$2" | tr '[:upper:]' '[:lower:]' | tr -c 'a-z0-9_-' '-')"
  local full="${team}-${suffix}"
  if [[ ${#full} -le 32 ]]; then
    echo "$full"
    return
  fi

  # h + 3 digits: short enough that even our longest role name (with a -N
  # repeat suffix) still fits alongside it; still enough entropy that two
  # concurrent teams colliding on it is not a realistic concern at this
  # tool's scale.
  local hash budget
  hash=$(printf 'h%03d' $(( $(printf '%s' "$full" | cksum | cut -d' ' -f1) % 1000 )))

  # Prefer keeping some of the team name: <team_trunc>-<hash>-<suffix>.
  budget=$((32 - ${#suffix} - ${#hash} - 2))
  if [[ $budget -ge 1 ]]; then
    echo "${team:0:$budget}-${hash}-${suffix}"
    return
  fi

  # No room for any team portion — <hash>-<suffix>.
  budget=$((32 - ${#suffix} - ${#hash} - 1))
  if [[ $budget -ge 0 ]]; then
    echo "${hash}-${suffix}"
    return
  fi

  # Suffix itself is too long even alone with the hash (an unusually long
  # role name combined with a double-digit repeat count) — truncate it too.
  budget=$((32 - ${#hash} - 1))
  echo "${hash}-${suffix:0:$budget}"
}

# muster_backend
# Which herdr front end to drive: "herdr" (classic TUI, `herdr` CLI) or "app"
# (Herdr.app, whose terminals live in herdr-core and are driven with `hc` and
# `herdr-app`). The two share no state — a classic workspace never shows up in
# the app or vice versa — so this follows where `muster` is being run from:
#   1. MUSTER_BACKEND=herdr|app, if set.
#   2. Inside a classic herdr pane ($HERDR_PANE_ID) → herdr. Checked before
#      the app, since classic herdr running inside an app terminal has both
#      set, and the inner one is where you're actually typing.
#   3. Inside an app terminal ($HC_TERMINAL_ID) → app.
#   4. A plain terminal → whichever server is running; refuse to guess if
#      both are.
# Exits non-zero (with a message) instead of guessing, so callers should
# assign it as `BACKEND="$(muster_backend)" || exit 1`.
muster_backend() {
  if [[ -n "${MUSTER_BACKEND:-}" ]]; then
    case "$MUSTER_BACKEND" in
      herdr | app) echo "$MUSTER_BACKEND"; return ;;
      *) muster_die "MUSTER_BACKEND must be 'herdr' or 'app', not '$MUSTER_BACKEND'" ;;
    esac
  fi
  if [[ -n "${HERDR_PANE_ID:-}" ]]; then echo herdr; return; fi
  if [[ -n "${HC_TERMINAL_ID:-}" ]]; then echo app; return; fi

  local herdr_up="" app_up=""
  command -v herdr >/dev/null 2>&1 &&
    herdr status server --json 2>/dev/null | jq -e '.running' >/dev/null 2>&1 && herdr_up=1
  command -v hc >/dev/null 2>&1 && hc server status >/dev/null 2>&1 && app_up=1

  if [[ -n "$herdr_up" && -n "$app_up" ]]; then
    muster_die "both a classic herdr server and Herdr.app (herdr-core) are running, and this isn't a pane of either — set MUSTER_BACKEND=herdr or MUSTER_BACKEND=app to pick one."
  fi
  if [[ -n "$herdr_up" ]]; then echo herdr; return; fi
  if [[ -n "$app_up" ]]; then echo app; return; fi
  muster_die "no herdr running — start classic herdr (\`herdr\`) or open Herdr.app first."
}

# muster_team_backend <state_file>
# The backend a team was started under. Teams belong to one backend for life,
# so stop-team/teams act through this, not the caller's own environment.
# State files from before the app backend existed have no field: classic.
muster_team_backend() {
  jq -r '.backend // "herdr"' "$1"
}

# The app backend lays panes out through the Herdr window, so it has to be
# open — `hc` alone would start agents nobody can see.
muster_require_app_window() {
  herdr-app status 2>/dev/null | jq -e '.space' >/dev/null 2>&1 ||
    muster_die "Herdr.app's window isn't open — open Herdr.app first (or set MUSTER_BACKEND=herdr to use classic herdr)."
}

# muster_app_new_space <name> <folder> <focus:true|false>
# muster_app_new_tab <space_id> <name> <folder>
# Create an app space/tab and print `<space_id> <tab_id> <shell_terminal>`.
# The app always opens a shell in a new space/tab; agents are started
# separately with `hc run` (so they get names, a real --cwd, and hc's managed
# launch), and muster_app_close_shell removes that shell once they're in.
muster_app_new_space() {
  herdr-app do space.new --name "$1" --folder "$2" --tab "$1" --focus "$3" |
    jq -r '"\(.space) \(.tab) \(.terminal)"'
}

muster_app_new_tab() {
  herdr-app do tab.new --space "$1" --name "$2" --folder "$3" --focus false |
    jq -r '"\(.space) \(.tab) \(.terminal)"'
}

# muster_app_close_shell <space_id> <tab_id> <shell_terminal> <expected_agents>
# Closes the placeholder shell pane once the tab's agents have been adopted
# into it. Closing it any earlier could leave the tab empty, so wait (briefly)
# until the app shows the agents' terminals in the tab first.
muster_app_close_shell() {
  local space="$1" tab="$2" shell="$3" expected="$4"
  local attempt=1 tab_json count pane
  while true; do
    tab_json=$(herdr-app ls | jq --arg sp "$space" --arg tb "$tab" \
      '.spaces[] | select(.id == $sp) | .tabs[] | select(.id == $tb)')
    count=$(jq --arg sh "$shell" '[.terminals[] | select(.terminal != $sh)] | length' <<<"$tab_json")
    [[ "$count" -ge "$expected" || $attempt -ge 20 ]] && break
    sleep 0.25
    attempt=$((attempt + 1))
  done
  if [[ "$count" -lt "$expected" ]]; then
    muster_log "only $count of $expected agents showed up in the tab yet — leaving its shell pane open"
    return 0
  fi
  pane=$(jq -r --arg sh "$shell" '.terminals[] | select(.terminal == $sh) | .pane' <<<"$tab_json")
  [[ -n "$pane" ]] && herdr-app do pane.close --pane "$pane" >/dev/null
}

# muster_app_pane_of <space_id> <tab_id> <terminal>
# Prints the pane the app shows <terminal> in, if any.
muster_app_pane_of() {
  herdr-app ls | jq -r --arg sp "$1" --arg tb "$2" --arg t "$3" \
    '.spaces[] | select(.id == $sp) | .tabs[] | select(.id == $tb) | .terminals[] | select(.terminal == $t) | .pane'
}

# muster_app_wait_in_tab <space_id> <tab_id> <terminal> <in|out>
# Waits (briefly) until the app shows <terminal> in the tab, or no longer
# does. Adoption, park and keep all land asynchronously.
muster_app_wait_in_tab() {
  local space="$1" tab="$2" terminal="$3" want="$4" attempt shown
  for ((attempt = 1; attempt <= 40; attempt++)); do
    shown=$(herdr-app ls | jq --arg sp "$space" --arg tb "$tab" --arg t "$terminal" \
      '[.spaces[] | select(.id == $sp) | .tabs[] | select(.id == $tb) | .terminals[] | select(.terminal == $t)] | length')
    [[ "$want" == "in" && "$shown" -gt 0 ]] && return 0
    [[ "$want" == "out" && "$shown" -eq 0 ]] && return 0
    sleep 0.1
  done
  return 1
}

# muster_app_name_pane <pane_id> <name>
# A freshly kept pane isn't renameable until its keep is applied, so retry.
muster_app_name_pane() {
  local pane="$1" name="$2" attempt
  for ((attempt = 1; attempt <= 40; attempt++)); do
    herdr-app do pane.rename --pane "$pane" --name "$name" >/dev/null 2>&1 && return 0
    sleep 0.1
  done
  muster_log "couldn't name pane $pane '$name' — leaving it unnamed"
}

# muster_app_place_agent <space_id> <tab_id> <terminal> <target_terminal> <right|down> <name>
# The app adopts a labelled terminal as a new column at the right of its tab,
# so a team would end up as a row of ever-thinner columns. To tile it like the
# classic backend instead, take the adopted terminal back out of the tab
# (park) and give it a pane split <direction> off <target_terminal>'s pane
# (keep places beside the focused pane).
muster_app_place_agent() {
  local space="$1" tab="$2" terminal="$3" target="$4" direction="$5" name="$6" pane
  muster_app_wait_in_tab "$space" "$tab" "$terminal" in ||
    muster_die "$name ($terminal) never showed up in its Herdr.app tab"
  herdr-app do terminal.park --terminal "$terminal" >/dev/null
  muster_app_wait_in_tab "$space" "$tab" "$terminal" out ||
    muster_die "couldn't take $name ($terminal) out of its Herdr.app tab to place it"
  herdr-app do pane.focus --terminal "$target" >/dev/null
  pane=$(herdr-app do terminal.keep --terminal "$terminal" --place "$direction" | jq -r '.pane // empty')
  [[ -n "$pane" ]] || muster_die "couldn't place $name ($terminal) $direction of $target in Herdr.app"
  muster_app_name_pane "$pane" "$name"
}

# muster_warn_if_untrusted <project_dir>
# claude stops at a "trust this folder?" dialog in a folder it hasn't been
# told to trust, and an agent stuck there never starts (or, in the app
# backend, never settles for `hc wait`). Worktrees inherit trust from their
# main repo, so only the project itself matters. Read-only: it just says so
# rather than editing ~/.claude.json behind running claude processes.
muster_warn_if_untrusted() {
  local project_dir="$1" config="$HOME/.claude.json"
  [[ -f "$config" ]] || return 0
  if ! jq -e --arg dir "$project_dir" '
        [.projects // {} | to_entries[] | select(.value.hasTrustDialogAccepted == true) | .key]
        | any(. as $k | $dir == $k or ($dir | startswith($k + "/")))' "$config" >/dev/null 2>&1; then
    muster_log "warning: claude hasn't been told to trust $project_dir yet — every agent will stop at its trust dialog until you accept it in each pane. Run \`claude\` here once and accept it to avoid that."
  fi
}

muster_require_role() {
  local role="$1"
  [[ -f "$MUSTER_HOME/agents/${role}.md" ]] || {
    echo "muster: unknown role '$role' (no agents/${role}.md). Available roles:" >&2
    ls "$MUSTER_HOME/agents" | sed 's/\.md$//' | sed 's/^/  - /' >&2
    exit 1
  }
}

muster_require_git_repo() {
  git -C "$1" rev-parse --is-inside-work-tree >/dev/null 2>&1 ||
    muster_die "'$1' is not a git repository — run this from inside your target project."
}

# muster_role_field <role> <field> [default]
# Extracts a field from an agent file's YAML frontmatter (the block between the
# first two `---` lines). Claude Code itself only reads name/description/model/
# color/tools from this block; the extra fields below (worktree, permission-mode,
# allowed-tools) are MusterAI-only metadata it silently ignores.
muster_role_field() {
  local role="$1" field="$2" default="${3:-}"
  local file="$MUSTER_HOME/agents/${role}.md"
  local fm val
  fm="$(awk '/^---$/{n++; next} n==1{print} n==2{exit}' "$file")"
  val="$(yq -r ".\"${field}\" // \"\"" <<<"$fm" 2>/dev/null)"
  if [[ -z "$val" || "$val" == "null" ]]; then
    val="$default"
  fi
  echo "$val"
}

muster_state_dir() {
  local dir="${MUSTER_STATE_DIR:-$HOME/.muster/teams}"
  mkdir -p "$dir"
  echo "$dir"
}

muster_state_file() {
  echo "$(muster_state_dir)/$1.json"
}

# Where an agent's isolated worktree lives: outside the project and outside
# the MusterAI repo, keyed by project name so different projects don't collide.
muster_worktree_path() {
  local project_dir="$1" name="$2"
  echo "$HOME/.muster/worktrees/$(basename "$project_dir")/${name}"
}

# muster_create_worktree <project_dir> <path> <branch>
# Creates a git worktree at <path> on a new branch <branch> off HEAD.
# Branch names are deterministic (muster/<instance-name>), so respawning the
# same instance name in the same project collides with a branch left behind
# by an earlier team `stop-team` never tore down (a manually-closed
# workspace, a crash, or simply an older MusterAI that didn't clean up
# branches yet). If the branch exists, isn't checked out anywhere, and is
# fully merged into HEAD, it's safe leftover — replaced automatically. If it
# has real unmerged commits, refuse rather than silently discard someone's
# actual work.
muster_create_worktree() {
  local project_dir="$1" path="$2" branch="$3"

  # Same reasoning for the worktree itself: a team that died mid-spin-up
  # (before its state file was written) leaves worktrees stop-team can't see.
  # If it's still on our branch with no uncommitted changes and nothing
  # unmerged, nothing is lost by replacing it.
  if [[ -e "$path" ]]; then
    if git -C "$project_dir" worktree list --porcelain | grep -qxF "worktree $path" &&
       [[ "$(git -C "$path" branch --show-current 2>/dev/null)" == "$branch" ]] &&
       [[ -z "$(git -C "$path" status --porcelain 2>/dev/null)" ]] &&
       git -C "$project_dir" merge-base --is-ancestor "$branch" HEAD 2>/dev/null; then
      muster_log "worktree $path already exists but is clean and fully merged (leftover from an earlier team) — replacing it"
      git -C "$project_dir" worktree remove --force "$path"
    else
      muster_die "worktree path already exists: $path (it has uncommitted or unmerged work, or isn't a muster worktree for '$branch' — review it, then pick a different instance name or clean it up first)"
    fi
  fi

  if git -C "$project_dir" show-ref --verify --quiet "refs/heads/$branch"; then
    if git -C "$project_dir" worktree list --porcelain | grep -qx "branch refs/heads/$branch"; then
      muster_die "branch '$branch' is already checked out in another worktree — run 'git -C \"$project_dir\" worktree list' to find it, or pick a different instance name."
    fi
    if git -C "$project_dir" merge-base --is-ancestor "$branch" HEAD 2>/dev/null; then
      muster_log "branch '$branch' already exists but is fully merged (leftover from an earlier team) — replacing it"
      git -C "$project_dir" branch -D "$branch" >/dev/null
    else
      muster_die "branch '$branch' already exists with commits not merged into $(git -C "$project_dir" branch --show-current) — likely real work from an earlier run that never got cleaned up. Review it first (git -C \"$project_dir\" log $branch), then either merge it or remove it yourself (git -C \"$project_dir\" branch -D $branch), or pick a different instance name."
    fi
  fi

  mkdir -p "$(dirname "$path")"
  git -C "$project_dir" worktree add -q -b "$branch" "$path" HEAD
}

# muster_launch_agent <team> <project_dir> <workspace_id> <tab_id> <pane_id> <role> <name> <worktree_path> <branch> <model_override> <dry_run:0|1> <agent_cwd>
# Resolves the role's model/permission-mode/allowed-tools, starts claude in an
# already-placed pane (or logs what it would run, under --dry-run), and records
# the agent in team state. Placement (which workspace/tab/pane, worktree setup)
# is the caller's job — spawn-agent and team each place panes differently.
#
# Uses the caller's $BACKEND. Under "app" there's no pane to start claude in:
# workspace_id/tab_id are the app space/tab, pane_id is ignored, and the agent
# is started with `hc run` in <agent_cwd>, labelled so the app adopts it into
# that tab as a pane named after the agent. Its terminal address is left in
# $MUSTER_LAST_TERMINAL for the caller to arrange it.
muster_launch_agent() {
  local team="$1" project_dir="$2" workspace_id="$3" tab_id="$4" pane_id="$5"
  local role="$6" name="$7" worktree_path="$8" branch="$9" model_override="${10}" dry_run="${11}" agent_cwd="${12}"

  local model permission_mode allowed_tools
  model="${model_override:-$(muster_role_field "$role" model sonnet)}"
  permission_mode="$(muster_role_field "$role" permission-mode "")"
  allowed_tools="$(muster_role_field "$role" allowed-tools "")"

  # Under the app backend, a role allowed to drive herdr (orchestrator) drives
  # hc instead, and gets the app variant of its instructions appended.
  local app_prompt="$MUSTER_HOME/prompts/${role}.app.md"
  if [[ "$BACKEND" == "app" ]]; then
    allowed_tools="$(sed 's/Bash(herdr \*)/Bash(hc *)/g' <<<"$allowed_tools")"
  fi

  local claude_args=(--agent "$role" --model "$model")
  [[ -n "$permission_mode" ]] && claude_args+=(--permission-mode "$permission_mode")
  [[ -n "$allowed_tools" ]] && claude_args+=(--allowed-tools "$allowed_tools")
  [[ "$BACKEND" == "app" && -f "$app_prompt" ]] && claude_args+=(--append-system-prompt-file "$app_prompt")

  if [[ "$BACKEND" == "app" ]]; then
    # --no-parent: hc otherwise ends an agent along with the terminal it was
    # started from — i.e. the whole team would die with the shell that ran
    # `muster`.
    local hc_args=(run --bg --json --no-parent --name "$name" --cwd "$agent_cwd"
      --label "herdr.space=$workspace_id" --label "herdr.tab=$tab_id" --label "muster.team=$team")
    if [[ "$dry_run" == "1" ]]; then
      muster_log "[dry-run] would run: hc ${hc_args[*]} -- claude ${claude_args[*]}"
      return 0
    fi
    muster_log "starting claude --agent $role ($model) as $name"
    local result
    result=$(hc "${hc_args[@]}" -- claude "${claude_args[@]}" 2>&1) ||
      muster_die "failed to start claude as $name: $result"
    pane_id="$(jq -r '.address' <<<"$result")"
    MUSTER_LAST_TERMINAL="$pane_id"
    muster_record_agent "$team" "$project_dir" "$workspace_id" "$name" "$role" "$tab_id" "$pane_id" "$worktree_path" "$branch"
    return 0
  fi

  if [[ "$dry_run" == "1" ]]; then
    muster_log "[dry-run] would run: herdr agent start '$name' --kind claude --pane '$pane_id' -- ${claude_args[*]}"
  else
    muster_log "starting claude --agent $role ($model) in pane $pane_id"
    # A pane split right before launch (the normal case — team creates the
    # whole grid before starting anyone) briefly leaves it "agent_pane_busy"
    # in herdr even though it's really at a shell prompt; the very next
    # attempt succeeds. Retry a few times on that specific error before
    # giving up; any other error fails immediately.
    local attempt=1 max_attempts=5 result rc error_code
    while true; do
      # The `if` guards this from set -e: a bare `result=$(...)` assignment
      # would abort the whole script on the very first failure, before the
      # retry logic below ever ran.
      if result=$(herdr agent start "$name" --kind claude --pane "$pane_id" -- "${claude_args[@]}" 2>&1); then
        rc=0
      else
        rc=$?
      fi
      [[ $rc -eq 0 ]] && break
      error_code=$(jq -r '.error.code // empty' <<<"$result" 2>/dev/null)
      if [[ "$error_code" == "agent_pane_busy" && $attempt -lt $max_attempts ]]; then
        muster_log "pane $pane_id still settling after being split — retrying ($attempt/$max_attempts)"
        sleep 0.3
        attempt=$((attempt + 1))
        continue
      fi
      muster_die "failed to start claude in pane $pane_id: $result"
    done
  fi

  # --dry-run should have zero lasting effect. Recording it anyway would let
  # a later real run under the same team/instance name silently collide: the
  # state file would already exist pointing at the (fake/throwaway) dry-run
  # workspace, so the real run's actual workspace would never get tracked —
  # stop-team would close the wrong one and orphan the real one forever.
  [[ "$dry_run" == "1" ]] && return 0

  muster_record_agent "$team" "$project_dir" "$workspace_id" "$name" "$role" "$tab_id" "$pane_id" "$worktree_path" "$branch"
}

# muster_record_agent <team> <project_dir> <workspace_id> <name> <role> <tab_id> <pane_id> <worktree_path> <branch>
# Under the app backend, workspace_id/tab_id are the app space/tab and pane_id
# is the agent's hc terminal address (e.g. t7) — what stop-team/teams need.
muster_record_agent() {
  local team="$1" project_dir="$2" workspace_id="$3" name="$4" role="$5" tab_id="$6" pane_id="$7" worktree_path="$8" branch="$9"
  local file tmp
  file="$(muster_state_file "$team")"
  if [[ ! -f "$file" ]]; then
    jq -n --arg team "$team" --arg backend "$BACKEND" --arg ws "$workspace_id" --arg proj "$project_dir" \
          --arg ts "$(date -u +%FT%TZ)" \
      '{team_name:$team, backend:$backend, workspace_id:$ws, project_dir:$proj, created_at:$ts, agents: []}' >"$file"
  fi
  tmp="$(mktemp)"
  jq --arg name "$name" --arg role "$role" --arg tab "$tab_id" --arg pane "$pane_id" \
     --arg wt "$worktree_path" --arg br "$branch" \
     '.agents += [{name:$name, role:$role, tab_id:$tab, pane_id:$pane, worktree_path:$wt, branch:$br}]' \
     "$file" >"$tmp" && mv "$tmp" "$file"
}
