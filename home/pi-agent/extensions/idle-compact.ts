/**
 * idle-compact — compact the context when the session sits idle.
 *
 * Why: pi's built-in auto-compaction only fires when context is about to
 * overflow (threshold) or after a provider overflow error. Claude Code
 * compacts while you are away, so the next prompt starts from a small, cheap
 * context instead of re-sending a full one. On DeepSeek (and most providers)
 * that is a direct saving on the first prompt after a pause.
 *
 * What:
 *   - On `agent_settled` (pi is truly idle — no retry, compaction retry, or
 *     queued continuation), read `ctx.getContextUsage()`.
 *   - If context is above 20% of the model window, arm a 60 s timer.
 *   - When the timer fires, if pi is still idle and context is still above
 *     20%, call `ctx.compact()`.
 *   - Any new run (`agent_start`), a manual/automatic compaction, or session
 *     shutdown cancels the timer. A new run that settles again re-arms it.
 *
 * Only fires once per settle: compaction itself does not emit `agent_settled`
 * and the timer is not re-armed after firing, so a context that stays over
 * 20% after compacting cannot loop.
 *
 * Tunable via env: PI_IDLE_COMPACT_PERCENT (default 20),
 *                 PI_IDLE_COMPACT_MS (default 60000).
 */

import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";

const THRESHOLD_PERCENT = numberFromEnv("PI_IDLE_COMPACT_PERCENT", 20);
const IDLE_MS = numberFromEnv("PI_IDLE_COMPACT_MS", 60_000);

function numberFromEnv(name: string, fallback: number): number {
	const raw = process.env[name];
	if (!raw) return fallback;
	const parsed = Number(raw);
	return Number.isFinite(parsed) && parsed >= 0 ? parsed : fallback;
}

export default function (pi: ExtensionAPI) {
	let timer: ReturnType<typeof setTimeout> | undefined;
	let pendingCtx: ExtensionContext | undefined;

	const cancel = () => {
		if (timer !== undefined) {
			clearTimeout(timer);
			timer = undefined;
		}
		pendingCtx = undefined;
	};

	const overThreshold = (ctx: ExtensionContext): number | null => {
		const usage = ctx.getContextUsage();
		if (!usage || usage.percent == null) return null;
		return usage.percent > THRESHOLD_PERCENT ? usage.percent : null;
	};

	const compactNow = (ctx: ExtensionContext) => {
		timer = undefined;
		pendingCtx = undefined;
		if (!ctx.isIdle()) return;
		const percent = overThreshold(ctx);
		if (percent == null) return;
		ctx.ui.notify(
			`idle-compact: context ${percent.toFixed(0)}% after ${Math.round(IDLE_MS / 1000)}s idle — compacting`,
			"info",
		);
		ctx.compact({
			onComplete: () => ctx.ui.notify("idle-compact: done", "info"),
			onError: (error) => ctx.ui.notify(`idle-compact failed: ${error.message}`, "error"),
		});
	};

	pi.on("agent_settled", async (_event, ctx) => {
		cancel();
		if (overThreshold(ctx) == null) return;
		pendingCtx = ctx;
		timer = setTimeout(() => {
			const c = pendingCtx;
			if (c) compactNow(c);
			else cancel();
		}, IDLE_MS);
		// Don't keep the process alive (print mode / RPC hosting).
		timer.unref?.();
	});

	// Any new run means the user (or a queued message) is active again.
	pi.on("agent_start", () => cancel());
	// Manual /compact or built-in auto-compaction makes our timer redundant.
	pi.on("session_before_compact", () => cancel());
	pi.on("session_shutdown", () => cancel());
}
