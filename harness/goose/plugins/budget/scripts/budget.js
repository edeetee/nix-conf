#!/usr/bin/env node
// Budget hook for goose: enforces a per-prompt USD cap using goose's own
// estimated cost (sessions.db sessions.accumulated_cost, whose messages carry
// metadata_json.usage.cost/costSource=estimated). Falls back to a tool-call cap
// when cost data is unavailable. Mirrors pi's budget.ts intent: the model is
// told, in-context, when the budget is gone so it finishes and reports.
// Tunable: GOOSE_BUDGET_USD (default 0.05, 0 disables cost check)
//          GOOSE_BUDGET_TOOL_CALLS (default 100, 0 disables call check)

const fs = require("fs");
const path = require("path");
const os = require("os");

const mode = process.argv[2] || "check";
const usdLimit = parseFloat(process.env.GOOSE_BUDGET_USD || "0.05");
const callLimit = parseInt(process.env.GOOSE_BUDGET_TOOL_CALLS || "100", 10);
const dir = path.join(os.homedir(), ".local", "state", "goose-budget");
const dbPath = path.join(os.homedir(), ".local", "share", "goose", "sessions", "sessions.db");
fs.mkdirSync(dir, { recursive: true });

let payload = {};
try {
  payload = JSON.parse(fs.readFileSync(0, "utf8") || "{}");
} catch {
  process.exit(0);
}
const sid = String(payload.session_id || "default");
const safe = sid.replace(/[^A-Za-z0-9_.-]/g, "_");
const callFile = path.join(dir, `${safe}.count`);
const baseFile = path.join(dir, `${safe}.base`);

function sessionCost() {
  try {
    const { DatabaseSync } = require("node:sqlite");
    const db = new DatabaseSync(dbPath, { readOnly: true });
    const row = db
      .prepare("select accumulated_cost from sessions where id = ?")
      .get(sid);
    db.close();
    return row && row.accumulated_cost != null ? Number(row.accumulated_cost) : null;
  } catch {
    return null;
  }
}

if (mode === "reset") {
  fs.writeFileSync(callFile, "0");
  const c = sessionCost();
  fs.writeFileSync(baseFile, c == null ? "" : String(c));
  process.exit(0);
}

let base = NaN;
try {
  base = parseFloat(fs.readFileSync(baseFile, "utf8").trim());
} catch {}
const cur = sessionCost();
const spent = cur != null && !Number.isNaN(base) ? Math.max(0, cur - base) : null;

if (usdLimit > 0 && spent != null && spent >= usdLimit) {
  process.stdout.write(
    JSON.stringify({
      decision: "block",
      reason:
        `Budget reached: this prompt spent $${spent.toFixed(4)} of $${usdLimit.toFixed(2)} ` +
        "(goose's estimated cost). Stop calling tools now and report what is done and what remains.",
    })
  );
  process.exit(0);
}

let count = 0;
try {
  count = parseInt(fs.readFileSync(callFile, "utf8").trim(), 10) || 0;
} catch {}
count += 1;
fs.writeFileSync(callFile, String(count));

if (callLimit > 0 && count > callLimit) {
  process.stdout.write(
    JSON.stringify({
      decision: "block",
      reason:
        `Tool budget reached (${callLimit} tool calls for this prompt). ` +
        "Stop calling tools now and report to the user what is done and what remains.",
    })
  );
}
process.exit(0);
