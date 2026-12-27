# harness — cross-harness agent behaviour

One place for the rules, hooks and QoL behaviour we want **every** coding/agent
harness to share (pi, MausBot, and later goose/Codex/Claude Code), so moving a
bot between harnesses does not change how it behaves.

Principle: **no cross-harness extension API exists.** Each harness has its own
extension mechanism (pi `extensions/*.ts`, MausBot `config.json`/`features`/
`everyBotRules`, Claude hooks, Codex config). So:

- the **behaviour** lives here as a description + (where useful) a plain script;
- each harness gets either a native implementation, a thin adapter, or the
  closest built-in setting — recorded in the table below;
- when a harness has no mechanism, fall back to an instruction in the shared
  `AGENTS.md`/`everyBotRules` or an out-of-band service (systemd timer, API
  gateway), never fork the harness.

## Current mapping

| Extension | Behaviour | pi (native) | MausBot (thin profile) | goose |
| --- | --- | --- | --- | --- |
| [`budget`](extensions/budget.md) | Cap spend per user request; model sees remaining budget | `home/pi-agent/extensions/budget.ts` | `usageCaps.server` / `usageCaps.bots` in `config.json` (daily/monthly, not per-request) + `maxTurnToolCalls`; per-request cap needs an API gateway | `harness/goose/plugins/budget` hook: 40 tool calls per prompt, in-context block reason (`GOOSE_BUDGET_TOOL_CALLS`), plus `GOOSE_MAX_TURNS=50`; no dollar cap (hooks carry no cost) |
| [`compact-bash-call`](extensions/compact-bash-call.md) | Keep bash tool-call row small in the UI (collapsed: 4 lines / 160 chars) | `home/pi-agent/extensions/compact-bash-call.ts` | UI is MausBot's own; only the semantic rule (keep command output small) goes in `everyBotRules` | goose renders its own tool rows; semantic rule in `~/.config/goose/.goosehints` → `harness/hints.md` |
| [`idle-compact`](extensions/idle-compact.md) | Compact context once idle so the next prompt is cheap | `home/pi-agent/extensions/idle-compact.ts` (+ `PI_IDLE_COMPACT_PERCENT`, `PI_IDLE_COMPACT_MS`) | `context.autoCompact` / `context.compactAt` (threshold-only, no idle timer) + `threads.eventLogRetentionDays` | `GOOSE_AUTO_COMPACT_THRESHOLD=0.2` (native compaction, threshold not idle timer) + rule in `.goosehints`; hook API cannot trigger compaction |

`pi` here = the pi coding agent (`~/.pi/agent`, shared `home/pi-agent/`).
`MausBot` = bots on homeserver-edt (`hosts/homeserver-edt/mausbot.nix`).
"skip pi here" means MausBot-native bots (DeepSeek API loop or pi engine) still
follow the same behavioural rules via `everyBotRules`/config, without depending
on pi's TypeScript extensions.

## Adding an extension

1. Write `extensions/<name>.md`: why, what, tunables, failure modes.
2. Implement the portable part as a script here if it is not harness-bound.
3. Add a column for the new harness to the table above and note where the
   adapter/config lives.
