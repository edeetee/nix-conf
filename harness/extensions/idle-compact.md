# idle-compact

**Why:** pi's built-in compaction only fires near overflow or after a provider
overflow error. Compacting while idle makes the next prompt start from a small,
cheap context instead of re-sending a full one.

**What:** on `agent_settled` (truly idle), if context > 20% of the window, arm
a 60 s timer; if still idle and still > 20% when it fires, call `ctx.compact()`.
New run / manual compaction / shutdown cancels it; fires once per settle.

**Tunables:** `PI_IDLE_COMPACT_PERCENT` (default 20), `PI_IDLE_COMPACT_MS`
(default 60000).

**Portable equivalent:** out-of-band maintenance (systemd timer or MausBot
automation) trimming old session/log storage, plus a lower auto-compact
threshold where the harness has one.

**Where applied:**
- pi: `home/pi-agent/extensions/idle-compact.ts`
- MausBot: `context.autoCompact: true`, `context.compactAt: 0.5` (threshold-only,
  no idle timer — closest native equivalent), `threads.eventLogRetentionDays: 30`
- goose: none — auto-compact override removed; relies on goose's own default
  threshold (aggressive compaction burned ~$0.04/min in a re-summarize loop)
