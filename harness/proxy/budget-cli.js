#!/usr/bin/env node
// budget — manage the local budget proxy: status, reset, cap.
const fs = require("fs");
const path = require("path");
const os = require("os");

const FILE = path.join(os.homedir(), ".local", "state", "budget-proxy", "state.json");
const DEFAULT_CAP = parseFloat(process.env.BUDGET_PROXY_DEFAULT_USD || "0.05");

function load() {
  try {
    return JSON.parse(fs.readFileSync(FILE, "utf8"));
  } catch {
    return { defaultCap: DEFAULT_CAP, conversations: {} };
  }
}
function save(s) {
  fs.mkdirSync(path.dirname(FILE), { recursive: true });
  fs.writeFileSync(FILE, JSON.stringify(s, null, 2));
  try { fs.chmodSync(FILE, 0o600); } catch {}
}

const [cmd, ...args] = process.argv.slice(2);
const state = load();
const cap = Number(state.defaultCap || DEFAULT_CAP);

if (!cmd || cmd === "help" || cmd === "--help") {
  console.log(
    `usage: budget <command>\n` +
      `  status             show per-conversation spend against the cap\n` +
      `  cap <usd>          set the per-prompt cap for all conversations\n` +
      `  reset [id|all]     reset spend for one conversation, or all (default: all)\n` +
      `  prune              drop conversations not seen in 7 days`
  );
  process.exit(0);
} else if (cmd === "status") {
  const convs = Object.entries(state.conversations || {}).filter(([, c]) => c && c.spent > 0 || c.updated);
  console.log(`cap: $${cap.toFixed(4)} per prompt   proxy: http://127.0.0.1:8798`);
  if (!convs.length) {
    console.log("no conversations yet");
    process.exit(0);
  }
  for (const [id, c] of convs) {
    const spent = Number(c.spent || 0);
    const left = Math.max(0, cap - spent);
    const when = c.updated ? new Date(c.updated).toISOString().replace("T", " ").slice(0, 19) : "-";
    console.log(
      `${id}  spent $${spent.toFixed(5)} / $${cap.toFixed(4)}  left $${left.toFixed(4)}  ${when}  ${c.label || ""}`
    );
  }
} else if (cmd === "cap") {
  const v = parseFloat(args[0]);
  if (!(v >= 0)) {
    console.error("budget cap: give a USD number, e.g. `budget cap 0.05`");
    process.exit(1);
  }
  state.defaultCap = v;
  save(state);
  console.log(`cap set to $${v.toFixed(4)} per prompt`);
} else if (cmd === "reset") {
  const which = args[0] || "all";
  if (which === "all") {
    for (const c of Object.values(state.conversations || {})) {
      if (c) c.spent = 0;
    }
    console.log("budget reset for all conversations");
  } else {
    if (!state.conversations || !state.conversations[which]) {
      console.error(`no conversation ${which}`);
      process.exit(1);
    }
    state.conversations[which].spent = 0;
    console.log(`budget reset for ${which}`);
  }
  save(state);
} else if (cmd === "prune") {
  const cutoff = Date.now() - 7 * 24 * 3600 * 1000;
  let n = 0;
  for (const [id, c] of Object.entries(state.conversations || {})) {
    if (!c.updated || c.updated < cutoff) {
      delete state.conversations[id];
      n++;
    }
  }
  save(state);
  console.log(`pruned ${n} conversation(s)`);
} else {
  console.error(`budget: unknown command ${cmd} (try: budget help)`);
  process.exit(1);
}
