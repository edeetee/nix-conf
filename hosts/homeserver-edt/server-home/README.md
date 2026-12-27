# Server home page (port 80)

The portal at **http://homeserver-edt.tailb2aa4b.ts.net/** (nginx on :80 →
`server-home` on 127.0.0.1:8082) shows every web service running on this box.

## How discovery works

Every refresh, `server-home`:

1. lists listening TCP ports with `ss -ltnH`;
2. probes each one over loopback with an HTTP GET (`/` by default, or the
   catalog entry's `path`);
3. shows any port that answers with a 2xx/3xx/401/403, plus any explicitly
   catalogued port that answers HTTP (e.g. a service whose UI lives at `/web`);
4. reads `<title>` and the favicon from the page when there is no catalog
   entry, and classifies where it listens:
   - **all interfaces** → link uses whatever host you opened the page with;
   - **Tailscale only** → link uses the MagicDNS name;
   - **specific LAN address** → link uses that address;
   - **loopback only** → card is marked **Server only** (no link from a phone).

Non-HTTP listeners (SSH, SMB, BitTorrent, AirPlay RTSP) simply never answer
HTTP and are ignored. A port that starts or stops answering appears or
disappears on the next refresh (the page refreshes itself every 15 s; the
button forces a rescan).

## Adding icons and context (for agents and humans)

Metadata lives in `catalog.json` next to this file and is read live — a change
is visible on the next refresh with **no rebuild**.

```sh
server-home-set --port 8090 \
  --name "Property Search" \
  --icon 🏠 \
  --description "Private Trade Me house-hunting map" \
  --group Apps

server-home-set --port 9510 --path /web       # page path to open
server-home-set --port 8080 --hidden          # hide an API/noise port
server-home-set --port 8080 --visible
server-home-set --port 9000 --url http://...  # full URL override
server-home-set --port 9000 --remove
server-home-set --list                        # show every entry
```

`--icon` takes an emoji or an image URL (`https://…` or a `/path` on the
service). Without an icon, the page uses the service's favicon, then a
coloured monogram.

The JSON schema (`catalog.json`, keyed by port):

```json
{
  "services": {
    "8090": {
      "name": "Property Search",
      "icon": "🏠",
      "description": "Private Trade Me house-hunting map",
      "group": "Apps",
      "path": "/",
      "url": null,
      "hidden": false
    }
  }
}
```

- `name` — display name (otherwise the page's `<title>`).
- `icon` — emoji or image URL/path.
- `description` — one line of context on the card.
- `group` — section/chip heading (`Services` if omitted).
- `path` — path opened inside the service (default `/`).
- `url` — full link override; the only way to link a loopback-only service
  (e.g. through a reverse proxy).
- `hidden` — drop the port from the page.

Changes to `catalog.json` belong in the same nix-conf commit as the service
that introduced them. The deployed app itself is
`hosts/homeserver-edt/server-home/{app.ts,index.html}` and its systemd unit is
`hosts/homeserver-edt/server-home.nix`.
