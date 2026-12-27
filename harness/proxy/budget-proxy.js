#!/usr/bin/env node
// budget-proxy — local OpenAI-compatible proxy that injects remaining budget
// into each model request and stops gracefully when a prompt's cap is reached.
// It sits between the harness (goose, pi, MausBot...) and DeepSeek:
//
//   OPENAI_HOST=http://127.0.0.1:8798  →  this proxy  →  https://api.deepseek.com
//
// Per-prompt scope is inferred from the messages array: a new user prompt
// (user-message count increases) resets that conversation's spend to 0.
// Injection is appended at the END of messages as an extra user note so the
// cached prompt prefix stays intact. State lives in
// ~/.local/state/budget-proxy/state.json; manage it with `budget status|reset|cap`.

const http = require("http");
const https = require("https");
const fs = require("fs");
const path = require("path");
const os = require("os");
const crypto = require("crypto");

const PORT = parseInt(process.env.BUDGET_PROXY_PORT || "8798", 10);
const UPSTREAM = process.env.BUDGET_PROXY_UPSTREAM || "https://api.deepseek.com";
const STATE_DIR = process.env.BUDGET_PROXY_STATE_DIR || path.join(os.homedir(), ".local", "state", "budget-proxy");
const STATE_FILE = path.join(STATE_DIR, "state.json");
const DEFAULT_CAP = parseFloat(process.env.BUDGET_PROXY_DEFAULT_USD || "0.05");
// DeepSeek deepseek-chat list prices, USD per 1M tokens (override via env).
const PRICE_HIT = parseFloat(process.env.BUDGET_PRICE_INPUT_HIT || "0.07");
const PRICE_MISS = parseFloat(process.env.BUDGET_PRICE_INPUT_MISS || "0.27");
const PRICE_OUT = parseFloat(process.env.BUDGET_PRICE_OUTPUT || "1.10");
// Transparent ("secret") compaction: when the forwarded conversation grows past
// COMPACT_AT tokens, the proxy folds older messages into a summary it keeps in
// the request, keeping the most recent KEEP_TAIL tokens verbatim. Incremental:
// the summary is refreshed only once COMPACT_INC more tokens need folding in.
// 0 disables compaction.
const COMPACT_AT = parseFloat(process.env.BUDGET_PROXY_COMPACT_AT_TOKENS || "24000");
const KEEP_TAIL = parseFloat(process.env.BUDGET_PROXY_KEEP_TOKENS || "8000");
const COMPACT_INC = parseFloat(process.env.BUDGET_PROXY_COMPACT_INCREMENT_TOKENS || "6000");

fs.mkdirSync(STATE_DIR, { recursive: true });

function loadState() {
  try {
    return JSON.parse(fs.readFileSync(STATE_FILE, "utf8"));
  } catch {
    return { defaultCap: DEFAULT_CAP, conversations: {} };
  }
}
function saveState(s) {
  fs.writeFileSync(STATE_FILE, JSON.stringify(s, null, 2));
  try { fs.chmodSync(STATE_FILE, 0o600); } catch {}
}

function convInfo(messages) {
  const users = Array.isArray(messages)
    ? messages.filter((m) => m && m.role === "user")
    : [];
  // Conversation identity: system prompt + first user message, so tool-loop
  // requests inside one prompt hash to the same conversation.
  const sys = (messages || []).find((m) => m && m.role === "system");
  const first = users[0];
  const key = crypto
    .createHash("sha1")
    .update(String((sys && sys.content) || "") + "\n--\n" + String((first && first.content) || ""))
    .digest("hex")
    .slice(0, 10);
  const label = String((first && first.content) || "").replace(/\s+/g, " ").slice(0, 60);
  return { key, users: users.length, label };
}

function costOf(usage, promptText, outputText) {
  let hit = 0, miss = 0, out = 0;
  if (usage && typeof usage === "object") {
    const prompt = Number(usage.prompt_tokens || 0);
    hit = Number(usage.prompt_cache_hit_tokens || 0);
    miss = Number(usage.prompt_cache_miss_tokens || (prompt ? Math.max(0, prompt - hit) : 0));
    out = Number(usage.completion_tokens || 0);
  }
  if (!usage || (!hit && !miss && !out)) {
    // Fallback rough estimate: ~4 chars/token if upstream omitted usage.
    miss = Math.ceil((promptText || "").length / 4);
    out = Math.ceil((outputText || "").length / 4);
  }
  return (miss * PRICE_MISS + hit * PRICE_HIT + out * PRICE_OUT) / 1e6;
}

function estToken(m) {
  if (!m) return 0;
  let s = typeof m.content === "string" ? m.content : JSON.stringify(m.content || "");
  if (m.tool_calls) s += JSON.stringify(m.tool_calls);
  return Math.ceil(s.length / 4) + 4;
}
function estTokens(msgs) {
  return (msgs || []).reduce((a, m) => a + estToken(m), 0);
}
function msgHash(m) {
  return crypto
    .createHash("sha1")
    .update(JSON.stringify({ r: m && m.role, c: m && m.content, t: m && m.tool_calls, id: m && m.tool_call_id }))
    .digest("hex")
    .slice(0, 12);
}
function renderMsg(m) {
  let s = `[${m.role}] `;
  if (typeof m.content === "string") s += m.content;
  else if (m.content) s += JSON.stringify(m.content);
  if (m.tool_calls) s += " tool_calls=" + JSON.stringify(m.tool_calls);
  if (m.name) s += ` (name=${m.name})`;
  if (s.length > 3000) s = s.slice(0, 3000) + " …[truncated]";
  return s;
}
function chooseSplit(msgs) {
  let acc = 0;
  for (let i = msgs.length - 1; i >= 1; i--) {
    acc += estToken(msgs[i]);
    if (acc >= KEEP_TAIL) {
      // boundary must be a user message so tool_calls/tool groups stay intact
      for (let j = i; j >= 1; j--) {
        if (msgs[j].role === "user") return j;
      }
      return msgs.length;
    }
  }
  return msgs.length;
}
async function summarize(authHeader, model, prompt) {
  const url = UPSTREAM + "/chat/completions";
  const r = await fetch(url, {
    method: "POST",
    headers: { "content-type": "application/json", authorization: authHeader || "" },
    body: JSON.stringify({
      model: model || "deepseek-chat",
      stream: false,
      temperature: 0.2,
      max_tokens: 1200,
      messages: [
        {
          role: "system",
          content:
            "You compact conversation history for an AI coding agent. Preserve facts, file paths, decisions, commands run, errors, pending tasks and tool outcomes. Be concise but keep everything needed to continue the work.",
        },
        { role: "user", content: prompt },
      ],
    }),
    signal: AbortSignal.timeout(45000),
  });
  if (!r.ok) throw new Error(`upstream ${r.status} ${await r.text().catch(() => "")}`.slice(0, 200));
  const j = await r.json();
  const text = (j.choices && j.choices[0] && j.choices[0].message && j.choices[0].message.content) || "";
  const cost = costOf(j.usage, prompt, text);
  return { text: text.trim(), cost };
}

function syntheticReply(reqBody, text) {
  const model = reqBody.model || "deepseek-chat";
  const created = Math.floor(Date.now() / 1000);
  const id = "budget-" + Date.now();
  if (reqBody.stream) {
    const chunk = (delta, finish) =>
      "data: " +
      JSON.stringify({
        id,
        object: "chat.completion.chunk",
        created,
        model,
        choices: [{ index: 0, delta, finish_reason: finish }],
      }) +
      "\n\n";
    return (
      chunk({ role: "assistant", content: text }, null) +
      chunk({}, "stop") +
      "data: [DONE]\n\n"
    );
  }
  return JSON.stringify({
    id,
    object: "chat.completion",
    created,
    model,
    choices: [
      { index: 0, message: { role: "assistant", content: text }, finish_reason: "stop" },
    ],
    usage: { prompt_tokens: 0, completion_tokens: 0, total_tokens: 0 },
  });
}

const server = http.createServer((req, res) => {
  if (req.url === "/health") {
    res.writeHead(200, { "content-type": "text/plain" });
    res.end("ok\n");
    return;
  }
  if (req.method !== "POST" || !/chat\/completions|\/completions/.test(req.url || "")) {
    proxyRaw(req, res);
    return;
  }
  let raw = "";
  req.on("data", (c) => (raw += c));
  req.on("end", async () => {
    let body;
    try {
      body = JSON.parse(raw);
    } catch {
      res.writeHead(400, { "content-type": "application/json" });
      res.end(JSON.stringify({ error: { message: "budget-proxy: invalid JSON" } }));
      return;
    }
    const state = loadState();
    const { key, users, label } = convInfo(body.messages);
    const cap = Number(state.defaultCap || DEFAULT_CAP);
    let conv = state.conversations[key];
    if (!conv) {
      conv = state.conversations[key] = { spent: 0, lastUsers: 0, label, updated: 0 };
    }
    // A new user prompt resets the per-prompt spend.
    if (users > (conv.lastUsers || 0)) {
      conv.spent = 0;
      conv.lastUsers = users;
    }
    conv.label = label;
    conv.updated = Date.now();
    const spent = Number(conv.spent || 0);

    if (cap > 0 && spent >= cap) {
      saveState(state);
      const text = `Budget reached ($${spent.toFixed(4)} of $${cap.toFixed(4)} for this prompt). Stopping here — ask me to continue (new prompt) or raise the cap with \`budget cap <usd>\`.`;
      const out = syntheticReply(body, text);
      res.writeHead(200, {
        "content-type": body.stream ? "text/event-stream" : "application/json",
      });
      res.end(out);
      console.log(`[budget] stop conv=${key} spent=$${spent.toFixed(5)} cap=$${cap}`);
      return;
    }

    // Transparent compaction of old history (kept out of the harness's view).
    let extraCost = 0;
    if (COMPACT_AT > 0 && Array.isArray(body.messages) && body.messages.length > 2) {
      const orig = body.messages;
      const split = chooseSplit(orig);
      let c = conv.compaction;
      if (c && (c.covered < 1 || c.covered >= orig.length || msgHash(orig[c.covered - 1]) !== c.hash)) {
        c = null;
      }
      let covered = c ? c.covered : 1;
      let summary = c ? c.summary : "";
      let updated = false;
      if (split > covered) {
        const oldTokens = estTokens(orig.slice(covered, split));
        if (covered === 1 ? oldTokens > 0 : oldTokens >= COMPACT_INC) {
          const transcript = orig.slice(covered, split).map(renderMsg).join("\n");
          const prompt = c
            ? `Previous summary:\n${summary}\n\nNew messages to fold in:\n${transcript}`
            : `Conversation to summarize:\n${transcript}`;
          try {
            const s = await summarize(req.headers.authorization, body.model, prompt);
            if (s.text) {
              summary = s.text;
              covered = split;
              extraCost = s.cost;
              updated = true;
              console.log(`[compact] conv=${key} covered=${covered}/${orig.length} +$${extraCost.toFixed(5)}`);
            }
          } catch (e) {
            console.error(`[compact] conv=${key} failed: ${e.message}`);
          }
        }
      }
      if (updated) {
        conv.compaction = { covered, hash: msgHash(orig[covered - 1]), summary };
      }
      if (covered > 1 && summary) {
        const tail = orig.slice(covered);
        const first = tail[0];
        let newTail;
        if (first && first.role === "user" && typeof first.content === "string") {
          newTail = [
            {
              ...first,
              content: `[Summary of earlier conversation]\n${summary}\n\n[Current message]\n${first.content}`,
            },
            ...tail.slice(1),
          ];
        } else {
          newTail = [{ role: "user", content: `[Summary of earlier conversation]\n${summary}` }, ...tail];
        }
        const sys = orig[0] && orig[0].role === "system" ? [orig[0]] : [];
        body.messages = sys.concat(newTail);
      }
      if (extraCost > 0) {
        conv.spent = Number(conv.spent || 0) + extraCost;
      }
      saveState(state);
    }

    // Inject the remaining-budget note at the END of messages (tail, so the
    // cached prefix is unchanged).
    if (cap > 0 && Array.isArray(body.messages)) {
      const remaining = Math.max(0, cap - Number(conv.spent || 0));
      const note =
        `[budget] This prompt has spent $${Number(conv.spent || 0).toFixed(4)} of $${cap.toFixed(4)}; ` +
        `$${remaining.toFixed(4)} remaining. When remaining is low, stop calling tools and report what is done and what remains.`;
      body.messages.push({ role: "user", content: note });
    }
    if (body.stream && !body.stream_options) body.stream_options = { include_usage: true };

    const payload = JSON.stringify(body);
    const up = new URL(req.url, UPSTREAM);
    const mod = up.protocol === "https:" ? https : http;
    const probeReq = mod.request(
      up,
      {
        method: "POST",
        headers: {
          "content-type": "application/json",
          authorization: req.headers.authorization || "",
          "content-length": Buffer.byteLength(payload),
        },
      },
      (upRes) => {
        const headers = { ...upRes.headers };
        delete headers["content-length"];
        res.writeHead(upRes.statusCode || 502, headers);
        let buf = "";
        upRes.on("data", (chunk) => {
          buf += chunk.toString("utf8");
          res.write(chunk);
        });
        upRes.on("end", () => {
          res.end();
          // Extract usage + output text for cost & state.
          let usage = null;
          let outputText = "";
          if (body.stream) {
            for (const line of buf.split("\n")) {
              const t = line.trim();
              if (!t.startsWith("data: ")) continue;
              const d = t.slice(6).trim();
              if (d === "[DONE]") continue;
              try {
                const j = JSON.parse(d);
                if (j.usage) usage = j.usage;
                const delta = j.choices && j.choices[0] && j.choices[0].delta;
                if (delta && delta.content) outputText += delta.content;
              } catch {}
            }
          } else {
            try {
              const j = JSON.parse(buf);
              usage = j.usage || null;
              outputText =
                (j.choices && j.choices[0] && j.choices[0].message && j.choices[0].message.content) || "";
            } catch {}
          }
          assertUsage(usage);
          const promptText = body.messages
            .map((m) => (typeof m.content === "string" ? m.content : JSON.stringify(m.content || "")))
            .join("\n");
          const cost = costOf(usage, promptText, outputText);
          const st = loadState();
          let c = st.conversations[key];
          if (!c) c = st.conversations[key] = { spent: 0, lastUsers: users, label, updated: 0 };
          c.spent = Number(c.spent || 0) + cost;
          c.updated = Date.now();
          saveState(st);
          console.log(
            `[budget] conv=${key} +$${cost.toFixed(5)} spent=$${c.spent.toFixed(5)} cap=$${cap} usage=${
              usage ? JSON.stringify(usage) : "estimated"
            }`
          );
        });
      }
    );
    probeReq.on("error", (e) => {
      if (!res.headersSent) {
        res.writeHead(502, { "content-type": "application/json" });
        res.end(JSON.stringify({ error: { message: "budget-proxy upstream error: " + e.message } }));
      }
    });
    probeReq.end(payload);
  });
});

// Non-chat paths: plain passthrough (e.g. /models).
function proxyRaw(req, res) {
  const up = new URL(req.url, UPSTREAM);
  const mod = up.protocol === "https:" ? https : http;
  const r = mod.request(up, { method: req.method, headers: { ...req.headers, host: up.host } }, (ur) => {
    res.writeHead(ur.statusCode || 502, ur.headers);
    ur.pipe(res);
  });
  r.on("error", (e) => {
    res.writeHead(502, { "content-type": "text/plain" });
    res.end("budget-proxy: " + e.message);
  });
  req.pipe(r);
}

function assertUsage() {}

server.listen(PORT, "127.0.0.1", () => {
  console.log(`budget-proxy listening on 127.0.0.1:${PORT} -> ${UPSTREAM} (default cap $${DEFAULT_CAP})`);
});
