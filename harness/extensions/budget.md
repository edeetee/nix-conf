# budget

**Why:** a long tool loop on a growing context is where spend goes; instructions
alone do not bound it. A/B measured: uncapped 62 s / $0.019 vs capped 18 s /
$0.0056, same score. The model knowing the remaining budget is what changed
behaviour.

**What:** per-user-request USD cap enforced from inside the loop (`PI_BUDGET_USD`
env on spawn). At 100% the agent is told to finish and report; at 130% it is
aborted. Advice text is opt-in (`PI_BUDGET_GUIDANCE=full`); default sends only
the numbers.

**Tunables:** `PI_BUDGET_USD`, `PI_BUDGET_GUIDANCE`.

**Portable equivalent:** put the cap at the model endpoint (API gateway /
per-key limits) so every harness is covered; and for MausBot,
`usageCaps.server` / `usageCaps.bots` (`dailyUsd`/`monthlyUsd`/`dailyTokens`/
`monthlyTokens`, `usageCaps.stops: unattended|everything`) plus
`maxTurnToolCalls`. Per-request granularity is not available natively.

**Where applied:**
- pi: `home/pi-agent/extensions/budget.ts`
- MausBot: `openai-compatible` instance via `harness/proxy` (env `OPENAI_COMPAT_URL`); `config.json` `usageCaps.*` (values set per server, not in the nix
  seed yet), `maxTurnToolCalls`
- goose: `harness/goose/plugins/budget` (hook plugin): per-prompt USD cap from goose's
  own estimated cost (`sessions.db` accumulated_cost delta, baseline reset on
  `UserPromptSubmit`) + 100-call fallback, in-context denial reason; `GOOSE_MAX_TURNS=50`

## Transparent compaction (proxy)

`budget-proxy` also compacts old history on the fly for every harness: when a
request exceeds `BUDGET_PROXY_COMPACT_AT_TOKENS` (default 24000) it summarizes
older messages via DeepSeek, keeps the last `BUDGET_PROXY_KEEP_TOKENS` (8000)
verbatim, and folds further chunks in only every
`BUDGET_PROXY_COMPACT_INCREMENT_TOKENS` (6000). The harness never sees the
compaction (its stored history stays intact). Summary calls count toward the
prompt budget; `0` disables.
