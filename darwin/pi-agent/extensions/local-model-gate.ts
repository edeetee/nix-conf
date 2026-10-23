/**
 * local-model-gate — offer the local llama.cpp model only while the server is awake.
 *
 * Why: homeserver-edt sleeps aggressively (it is a ~50 W idle box), so a `models.json`
 * entry for `local/qwen3.6-35b-a3b` sat in `/model` and in Ctrl+P cycling even when
 * nothing was listening on port 8080. Selecting a dead local model is the worst of both
 * worlds: it looks free, and the first request fails. A models.json entry cannot be
 * conditional, so the provider is defined here instead and registered only after a
 * health probe answers. `models.json` therefore no longer lists `local`.
 *
 * Cost: one HTTP probe at startup, capped at LOCAL_LLM_PROBE_MS (it is the LAN, so
 * normally a few ms; the cap only matters when the host is asleep and the connect
 * hangs). Nothing polls afterwards: `/local-model` re-probes on demand, which covers
 * waking the server mid-session. A server that falls asleep mid-session leaves the
 * model listed until the next probe — requests then fail normally, which is the honest
 * signal, and yanking the model out from under an active session would be worse.
 *
 * Env: LOCAL_LLM_BASE_URL (default http://homeserver-edt.local:8080)
 *      LOCAL_LLM_PROBE_MS (default 800)
 */
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

const BASE_URL = (process.env.LOCAL_LLM_BASE_URL ?? "http://homeserver-edt.local:8080").replace(/\/+$/, "");
const PROBE_TIMEOUT_MS = Number(process.env.LOCAL_LLM_PROBE_MS ?? 800);

/** Kept in step with modules/nixos/llama-cpp.nix (context is capped by the 15 GiB box). */
const MODELS = [
	{
		id: "qwen3.6-35b-a3b",
		name: "Qwen3.6-35B-A3B (local, 16k)",
		contextWindow: 131072,
		maxTokens: 4096,
		reasoning: true,
		input: ["text"] as const,
		cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 },
	},
];

async function reachable(): Promise<boolean> {
	try {
		const res = await fetch(`${BASE_URL}/health`, { signal: AbortSignal.timeout(PROBE_TIMEOUT_MS) });
		await res.body?.cancel().catch(() => {});
		return res.ok;
	} catch {
		return false;
	}
}

export default async function (pi: ExtensionAPI) {
	let registered = false;

	const register = () => {
		if (registered) return;
		pi.registerProvider("local", {
			baseUrl: `${BASE_URL}/v1`,
			api: "openai-completions",
			apiKey: "local",
			models: MODELS as unknown as Parameters<typeof pi.registerProvider>[1]["models"],
		});
		registered = true;
	};

	// An async factory is awaited before startup model selection, so a reachable server
	// is in the catalog before the first `/model` and `pi --list-models`.
	if (await reachable()) register();

	pi.registerCommand("local-model", {
		description: `Probe ${BASE_URL} and add the local model if the server is awake`,
		handler: async (_args, ctx) => {
			if (registered) {
				ctx.ui.notify("local model already registered", "info");
				return;
			}
			if (await reachable()) {
				register();
				ctx.ui.notify("local model registered — pick it with /model", "success");
			} else {
				ctx.ui.notify(`no answer from ${BASE_URL} (server asleep?)`, "warning");
			}
		},
	});
}
