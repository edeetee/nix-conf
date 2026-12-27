#!/usr/bin/env node
// Budget hook for goose: caps tool calls per user prompt (a spend proxy —
// goose hooks carry no token/cost numbers). Mirrors pi's budget.ts intent:
// the model is told, in-context, when the budget is gone so it finishes and
// reports instead of looping. Tunable: GOOSE_BUDGET_TOOL_CALLS (default 40).

const fs = require("fs");
const path = require("path");
const os = require("os");

const mode = process.argv[2] || "check";
const limit = parseInt(process.env.GOOSE_BUDGET_TOOL_CALLS || "40", 10);
const dir = path.join(os.homedir(), ".local", "state", "goose-budget");
fs.mkdirSync(dir, { recursive: true });

let payload = {};
try {
  payload = JSON.parse(fs.readFileSync(0, "utf8") || "{}");
} catch {
  process.exit(0);
}
const sid = String(payload.session_id || "default").replace(/[^A-Za-z0-9_.-]/g, "_");
const file = path.join(dir, `${sid}.count`);

if (mode === "reset") {
  fs.writeFileSync(file, "0");
  process.exit(0);
}

let count = 0;
try {
  count = parseInt(fs.readFileSync(file, "utf8").trim(), 10) || 0;
} catch {}
count += 1;
fs.writeFileSync(file, String(count));

if (count > limit) {
  process.stdout.write(
    JSON.stringify({
      decision: "block",
      reason:
        `Tool budget reached (${limit} tool calls for this prompt). ` +
        "Stop calling tools now and report to the user what is done and what remains.",
    })
  );
}
process.exit(0);
