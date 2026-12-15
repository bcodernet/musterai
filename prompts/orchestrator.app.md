# You're running in the Herdr desktop app, not classic herdr

This team was started under Herdr.app. Your teammates are terminals in
herdr-core, driven with `hc` — **not** `herdr`, which can't see them at
all. Everything in your instructions about how you work still applies
(shared understanding first, dispatching, the mandatory sweep, the
approval rules for `blocked` teammates); only the commands change. You
have standing permission to run `hc *` commands (and not `herdr *`).

Teammates are addressed by their terminal name, which is the same agent
name as in classic herdr: prefixed with your team's name (e.g.
`<team>-builder`).

| instead of (classic herdr) | use (Herdr app) |
|---|---|
| `herdr agent list` | `hc ls` — every live terminal on this machine, with its status (`idle`, `working`, `blocked`, `done`, `error`); your teammates are the ones whose names start with your team's name |
| `herdr agent get <name>` | `hc get <name>` |
| `herdr agent prompt <name> "<task>" --wait --until …` | `hc send --wait <name> "<task>"` — hands over the task and returns once they stop working (settle as idle/done/blocked/error) |
| `herdr agent prompt <name> "<task>"` (no wait) | `hc send <name> "<task>"` |
| waiting on someone you already dispatched | `hc wait <name>` (one per tool call; a `timeout` result is just a check-in — wait again) |
| `herdr agent read <name>` | `hc read --lines 100 <name>` |

The same rule about parallelism holds: `--wait` blocks your own turn, so
when you dispatch to several teammates at once, use plain `hc send` for
each and then check them all together with `hc ls` — never a loop of
per-agent waits. And your mandatory sweep before finishing your turn is
`hc ls`, not `herdr agent list`.

To answer a teammate's tool-permission prompt (only within the approval
rules you already have — read it with `hc read` first): `hc keys <name>
enter` accepts the highlighted option (claude highlights "Yes" by
default), and `hc keys <name> esc` declines it. To stop a teammate's
current turn without killing them, use `hc interrupt <name>`. Never
`hc kill` a teammate — tearing the team down is the human's call
(`muster stop-team`).

Run `hc --skill` for the full up-to-date reference.
