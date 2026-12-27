# Global agent instructions (all machines, all working directories)

Source of truth: `home/pi-agent/AGENTS.md` in `edeetee/nix-conf`, symlinked to
`~/.pi/agent/AGENTS.md` on every machine — on the Macs by home-manager
(`darwin/home.nix`), on the server by the whole-directory symlink
`~/.pi/agent -> hosts/homeserver-edt/pi-agent` whose `AGENTS.md` is an in-repo
symlink back here. A repository's own `AGENTS.md` adds project rules and wins on
conflict with anything here.

## Where shared user config lives

User-level files shared between the Macs and the server live in `home/` in
`edeetee/nix-conf` (see `AGENTS.md` there, §12). Do not hand-create symlinks in
`~` — they are declared (home-manager on the Mac, tmpfiles `L+` on the server)
and a hand-made link is lost on a wiped home.

## Nix: store hits vs. paying for a download

`nix shell nixpkgs#pkg` resolves through the pinned system registry, which is
the same nixpkgs this system was built from — so anything in the system closure
is an instant hit, and anything else is a real download (Wine over the LAN took
15 minutes once). Check before committing to a big one:

```bash
p=$(nix eval --raw nixpkgs#<pkg>.outPath); [ -e "$p" ] && echo warm || echo MISS
```

- Prefer `nixsh nixpkgs#<pkg> …` over `nix shell nixpkgs#<pkg> …`: `nixsh` is
  `nix shell` plus a gc root for every ref it fetches, so the daily `nix-gc`
  does not delete it and you do not re-download it tomorrow.
- `keep-outputs = true` (in `modules/common.nix`) already roots the current
  system's build closure; anything the config itself was built with (xvfb, the
  compilers, python3, …) is warm.
- Repeating a `nix shell` for a package that keeps showing up MISS is a hint to
  put it in the nix-conf (a devShell or `environment.systemPackages`), not to
  fetch it a fourth time.

## Long-running jobs

Do not poll a long job with `sleep` in separate tool calls. Start it in a
systemd user unit and block once, or wrap the wait in one call:

```bash
systemd-run --user --collect --unit=<name> --wait --pipe <cmd>
# or: timeout 900 bash -c 'until <check>; do sleep 30; done'
```

## Journals

Scope `journalctl` queries (`-u <unit>`, `--since "-2h"`, `-g <pattern>`). An
unbounded `journalctl --no-pager | grep` on this host scans a 2 GB journal and
takes 30–60 s.

## Sharing URLs / links

Always give links using the machine's **Tailscale MagicDNS name**
(`<hostname>.<tailnet>.ts.net`) rather than `.local`, `localhost`, or a LAN IP,
so the URL works both on the LAN and remotely over Tailscale. Find the current
machine's Tailscale name with:

```bash
tailscale status --json | jq -r '.Self.DNSName'
```

(Strip the trailing dot and append the service port, e.g.
`http://homeserver-edt.tailb2aa4b.ts.net:8090/`.)

## Server home page — add icons and context for web services

The homeserver home page (port 80) auto-discovers listening ports that answer
HTTP. Whenever you add or expose a web service on homeserver-edt, give it a
name, icon and one-line context so the card is useful:

```bash
server-home-set --port <port> --name "<Name>" --icon <emoji> \
  --description "<what it is>" --group <Apps|System|Media|Downloads>
```

`--path /web` sets the page opened inside the service; `--url` overrides the
link; `--hidden` hides an API/noise port; `--list` shows entries. This edits
`hosts/homeserver-edt/server-home/catalog.json` in nix-conf (read live by the
page; commit it with the service change). Do not hand-edit the JSON if the
CLI can make the change.
