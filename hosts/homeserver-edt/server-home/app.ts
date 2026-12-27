// Server home page: discovers listening TCP ports that answer HTTP and merges
// optional catalog metadata (name/icon/description/group) from catalog.json.
//
// Runs under Bun (see ../server-home.nix). No external requests: it only probes
// loopback ports on this box and reads the local catalog file.

import { execFileSync } from "node:child_process";
import { readFileSync, statSync } from "node:fs";
import { join } from "node:path";

const PORT = Number(process.env.SERVER_HOME_PORT ?? 8082);
const HOST = process.env.SERVER_HOME_HOST ?? "127.0.0.1";
const CATALOG_PATH =
  process.env.SERVER_HOME_CATALOG ?? join(import.meta.dir, "catalog.json");
const SS_BIN = process.env.SERVER_HOME_SS ?? "ss";
const TAILSCALE_BIN = process.env.SERVER_HOME_TAILSCALE ?? "tailscale";

const PROBE_TIMEOUT_MS = 1500;
const FAVICON_TIMEOUT_MS = 700;
const CACHE_TTL_MS = 10_000;
const DASHBOARD_PORTS = new Set([80, PORT]); // nginx itself and this app

const indexHtml = readFileSync(join(import.meta.dir, "index.html"), "utf8");
const faviconSvg = `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 64 64">
<defs><linearGradient id="g" x1="0" y1="0" x2="1" y2="1"><stop stop-color="#3b82f6"/><stop offset="1" stop-color="#8b5cf6"/></linearGradient></defs>
<rect width="64" height="64" rx="16" fill="url(#g)"/>
<rect x="14" y="14" width="15" height="15" rx="4" fill="#fff" fill-opacity=".95"/>
<rect x="35" y="14" width="15" height="15" rx="4" fill="#fff" fill-opacity=".7"/>
<rect x="14" y="35" width="15" height="15" rx="4" fill="#fff" fill-opacity=".7"/>
<rect x="35" y="35" width="15" height="15" rx="4" fill="#fff" fill-opacity=".95"/>
</svg>`;

type CatalogEntry = {
  name?: string;
  icon?: string;
  description?: string;
  group?: string;
  path?: string;
  url?: string;
  hidden?: boolean;
};

type Listener = { port: number; addrs: Set<string> };
type Reach = "all" | "lan" | "tailscale" | "loopback";

type Service = {
  port: number;
  name: string;
  description: string;
  icon: string;
  group: string;
  path: string;
  url: string | null;
  reach: Reach;
  host: string | null;
  tailscaleHost: string;
  status: number;
  faviconPath: string | null;
  catalogued: boolean;
};

type ScanResult = { generatedAt: string; services: Service[] };

// --- listeners -------------------------------------------------------------

function parseSs(): Map<number, Listener> {
  const out = new Map<number, Listener>();
  let text = "";
  try {
    text = execFileSync(SS_BIN, ["-ltnH"], {
      encoding: "utf8",
      timeout: 2500,
    });
  } catch {
    return out;
  }
  for (const line of text.split("\n")) {
    const t = line.trim().split(/\s+/);
    if (t.length < 4) continue;
    const local = t[3];
    const i = local.lastIndexOf(":");
    if (i <= 0) continue;
    const port = Number(local.slice(i + 1));
    if (!Number.isInteger(port) || port <= 0) continue;
    let addr = local.slice(0, i);
    if (addr.startsWith("[")) addr = addr.slice(1);
    if (addr.endsWith("]")) addr = addr.slice(0, -1);
    addr = addr.replace(/%.*$/, "").toLowerCase();
    let l = out.get(port);
    if (!l) {
      l = { port, addrs: new Set() };
      out.set(port, l);
    }
    l.addrs.add(addr);
  }
  return out;
}

function isLoopback(addr: string): boolean {
  return addr === "::1" || addr === "localhost" || /^127\./.test(addr);
}

function isWildcard(addr: string): boolean {
  return addr === "0.0.0.0" || addr === "::" || addr === "*" || addr === "";
}

function isTailscaleAddr(addr: string): boolean {
  // CGNAT 100.64.0.0/10, or our Tailscale ULA prefix.
  if (/^100\./.test(addr)) {
    const second = Number(addr.split(".")[1]);
    return second >= 64 && second <= 127;
  }
  return addr.startsWith("fd7a:115c:a1e0:");
}

function isLinkLocal(addr: string): boolean {
  return addr.startsWith("fe80:") || addr.startsWith("169.254.");
}

function classify(addrs: Set<string>): { reach: Reach; host: string | null } {
  const list = [...addrs];
  if (list.some(isWildcard)) return { reach: "all", host: null };
  const external = list.filter((a) => !isLoopback(a) && !isLinkLocal(a));
  if (external.length === 0) return { reach: "loopback", host: null };
  const lan = external.find((a) => !isTailscaleAddr(a));
  if (!lan) return { reach: "tailscale", host: null };
  return { reach: "lan", host: lan };
}

// --- catalog ---------------------------------------------------------------

let catalogCache: {
  path: string;
  mtimeMs: number;
  services: Record<string, CatalogEntry>;
} | null = null;

function loadCatalog(): Record<string, CatalogEntry> {
  try {
    const st = statSync(CATALOG_PATH);
    if (catalogCache && catalogCache.mtimeMs === st.mtimeMs && catalogCache.path === CATALOG_PATH) {
      return catalogCache.services;
    }
    const raw = JSON.parse(readFileSync(CATALOG_PATH, "utf8"));
    const services =
      raw && typeof raw === "object" && raw.services && typeof raw.services === "object"
        ? raw.services
        : {};
    catalogCache = { path: CATALOG_PATH, mtimeMs: st.mtimeMs, services };
    return services;
  } catch {
    return catalogCache?.services ?? {};
  }
}

// --- tailscale -------------------------------------------------------------

let tsCache = { at: 0, host: "" };

function tailscaleHost(): string {
  if (Date.now() - tsCache.at < 300_000) return tsCache.host;
  let host = "";
  try {
    const out = execFileSync(TAILSCALE_BIN, ["status", "--json"], {
      encoding: "utf8",
      timeout: 2500,
      stdio: ["ignore", "pipe", "ignore"],
    });
    const j = JSON.parse(out);
    host = String(j?.Self?.DNSName ?? "").replace(/\.$/, "");
  } catch {}
  tsCache = { at: Date.now(), host };
  return host;
}

// --- probing ---------------------------------------------------------------

function decodeEntities(s: string): string {
  return s
    .replace(/&nbsp;/gi, " ")
    .replace(/&amp;/gi, "&")
    .replace(/&lt;/gi, "<")
    .replace(/&gt;/gi, ">")
    .replace(/&quot;/gi, '"')
    .replace(/&#0?39;|&apos;/gi, "'")
    .replace(/&#x([0-9a-f]+);/gi, (_, h) => String.fromCodePoint(parseInt(h, 16)))
    .replace(/&#(\d+);/g, (_, d) => String.fromCodePoint(Number(d)));
}

function extractTitle(html: string): string {
  const m = html.match(/<title[^>]*>([\s\S]*?)<\/title>/i);
  if (!m) return "";
  return decodeEntities(m[1]).replace(/\s+/g, " ").trim().slice(0, 90);
}

function localPathFor(href: string, base: string): string | null {
  try {
    const u = new URL(decodeEntities(href), base);
    const b = new URL(base);
    if (
      ["127.0.0.1", "localhost", "[::1]", "::1", "0.0.0.0"].includes(u.hostname) ||
      u.port === b.port
    ) {
      return u.pathname + u.search;
    }
  } catch {}
  return null;
}

function extractFavicon(html: string, finalUrl: string): string | null {
  const linkRe = /<link\b[^>]*>/gi;
  let m: RegExpExecArray | null;
  while ((m = linkRe.exec(html))) {
    const attrs: Record<string, string> = {};
    const attrRe = /([a-zA-Z_:][-a-zA-Z0-9_:.]*)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+))/g;
    let a: RegExpExecArray | null;
    while ((a = attrRe.exec(m[0]))) {
      attrs[a[1].toLowerCase()] = a[2] ?? a[3] ?? a[4] ?? "";
    }
    const rel = (attrs.rel ?? "").toLowerCase();
    if (!attrs.href || !/(^|\s)(icon|shortcut icon|apple-touch-icon)(\s|$)/.test(rel)) continue;
    const p = localPathFor(attrs.href, finalUrl);
    if (p) return p;
  }
  return null;
}

type Probe = {
  status: number;
  contentType: string;
  title: string;
  faviconFromHtml: string | null;
  finalUrl: string;
};

async function probe(port: number, path: string): Promise<Probe | null> {
  const clean = path.startsWith("/") ? path : "/" + path;
  const url = `http://127.0.0.1:${port}${clean}`;
  let res: Response;
  try {
    res = await fetch(url, {
      redirect: "follow",
      signal: AbortSignal.timeout(PROBE_TIMEOUT_MS),
      headers: {
        "user-agent": "server-home/1.0",
        accept: "text/html,application/xhtml+xml,application/json;q=0.9,*/*;q=0.8",
      },
    });
  } catch {
    return null;
  }
  const contentType = (res.headers.get("content-type") ?? "").toLowerCase();
  let html = "";
  if (contentType.includes("text/html")) {
    try {
      html = (await res.text()).slice(0, 250_000);
    } catch {}
  } else {
    try {
      await res.body?.cancel();
    } catch {}
  }
  const finalUrl = res.url || url;
  return {
    status: res.status,
    contentType,
    title: extractTitle(html),
    faviconFromHtml: extractFavicon(html, finalUrl),
    finalUrl,
  };
}

async function probeFavicon(finalUrl: string): Promise<string | null> {
  try {
    const u = new URL("/favicon.ico", finalUrl);
    const res = await fetch(u.href, {
      signal: AbortSignal.timeout(FAVICON_TIMEOUT_MS),
      headers: { "user-agent": "server-home/1.0" },
    });
    const ct = (res.headers.get("content-type") ?? "").toLowerCase();
    if (res.ok && ct.startsWith("image/")) {
      await res.body?.cancel();
      return "/favicon.ico";
    }
    await res.body?.cancel();
  } catch {}
  return null;
}

// --- scan ------------------------------------------------------------------

let scanCache: ScanResult | null = null;
let scanPromise: Promise<ScanResult> | null = null;

async function scanAll(): Promise<ScanResult> {
  const listeners = parseSs();
  const catalog = loadCatalog();
  const tsHost = tailscaleHost();
  const services: Service[] = [];

  await Promise.all(
    [...listeners.values()].map(async (l) => {
      if (DASHBOARD_PORTS.has(l.port)) return;
      const rawCat = catalog[String(l.port)];
      const cat: CatalogEntry | null = rawCat && typeof rawCat === "object" ? rawCat : null;
      if (cat?.hidden) return;

      const basePath =
        typeof cat?.path === "string" && cat.path.trim() ? cat.path.trim() : "/";
      const p = await probe(l.port, basePath);
      if (!p) return;

      const catalogued = cat !== null;
      const acceptable =
        catalogued ||
        (p.status >= 200 && p.status < 400) ||
        p.status === 401 ||
        p.status === 403;
      if (!acceptable) return;

      const faviconPath =
        p.faviconFromHtml ?? (typeof cat?.icon === "string" && cat.icon ? null : await probeFavicon(p.finalUrl));

      const cls = classify(l.addrs);
      const autoTitle = p.title && !/^loading\.\.\.$/i.test(p.title) ? p.title : "";
      const name =
        (typeof cat?.name === "string" && cat.name.trim().slice(0, 120)) ||
        autoTitle ||
        `Port ${l.port}`;

      services.push({
        port: l.port,
        name,
        description: typeof cat?.description === "string" ? cat.description.trim().slice(0, 300) : "",
        icon: typeof cat?.icon === "string" ? cat.icon.trim() : "",
        group:
          (typeof cat?.group === "string" && cat.group.trim()) ||
          (cls.reach === "loopback" ? "Server only" : "Services"),
        path: basePath,
        url: typeof cat?.url === "string" && cat.url.trim() ? cat.url.trim() : null,
        reach: cls.reach,
        host: cls.host,
        tailscaleHost: tsHost,
        status: p.status,
        faviconPath,
        catalogued,
      });
    }),
  );

  services.sort(
    (a, b) =>
      a.group.localeCompare(b.group, undefined, { sensitivity: "base" }) ||
      a.name.localeCompare(b.name, undefined, { sensitivity: "base" }) ||
      a.port - b.port,
  );
  return { generatedAt: new Date().toISOString(), services };
}

async function getScan(force = false): Promise<ScanResult> {
  if (
    !force &&
    scanCache &&
    Date.now() - Date.parse(scanCache.generatedAt) < CACHE_TTL_MS
  ) {
    return scanCache;
  }
  if (scanPromise) return scanPromise;
  scanPromise = scanAll()
    .then((r) => {
      scanCache = r;
      return r;
    })
    .finally(() => {
      scanPromise = null;
    });
  return scanPromise;
}

// --- http ------------------------------------------------------------------

Bun.serve({
  hostname: HOST,
  port: PORT,
  async fetch(req) {
    const url = new URL(req.url);
    if (req.method !== "GET" && req.method !== "HEAD") {
      return new Response("Method Not Allowed", { status: 405 });
    }
    if (url.pathname === "/api/services") {
      const force = url.searchParams.get("refresh") === "1";
      const data = await getScan(force);
      return Response.json(data, { headers: { "cache-control": "no-store" } });
    }
    if (url.pathname === "/api/health") return Response.json({ ok: true });
    if (url.pathname === "/" || url.pathname === "/index.html") {
      return new Response(indexHtml, {
        headers: { "content-type": "text/html; charset=utf-8", "cache-control": "no-cache" },
      });
    }
    if (url.pathname === "/favicon.svg") {
      return new Response(faviconSvg, {
        headers: { "content-type": "image/svg+xml", "cache-control": "public, max-age=86400" },
      });
    }
    if (url.pathname === "/favicon.ico") return new Response(null, { status: 204 });
    return new Response("Not Found", { status: 404 });
  },
});

console.log(`server-home listening on http://${HOST}:${PORT}`);
