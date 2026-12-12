# Plan: Tailscale as the private network, replacing ZeroTier

**Status:** in progress. **Landed:** the `services.tailscale` daemon for the NixOS
hosts (gated out of Darwin in `modules/common.nix`), the `tailscale-app` cask plus
a login-time launch agent for the Macs (`darwin/configuration.nix`), Avahi's
`denyInterfaces = [ "tailscale0" ]` on the homeserver, the DNS decision
(`--accept-dns=false` on the servers, MagicDNS on the clients — §3.6; the only
open part is *which* resolver would own a `*.ts.net` stub, §3.6.1, and today's
answer is none), and **`homeserver-edt` is enrolled** (2026-12-13, one interactive
`sudo tailscale up --accept-dns=false`): `100.77.48.49`, `CorpDNS: false` verified,
`resolv.conf` untouched, mDNS unaffected, iPhone reachable directly over the LAN
route. **Not done:** `rpi3b` is not enrolled (it needs the same one interactive
`sudo tailscale up`), **`homeserver-edt` is an untagged user device and its key
expires 2027-06-10** — §3.3's `tag:server` is now the next real task, not a
decision, and **ZeroTier is still enabled on `rpi3b`** — deliberately, because it
is currently the only remote path to that box (§3.8, §7 step 8). Decisions marked
❓ still need an answer before the router/ACL work.

**Goal:** reach every machine in the house from anywhere, with **no public IP, no
port forwarding and nothing that has to stay awake**: `homeserver-edt`, `rpi3b`,
the MacBooks and the phone in one tailnet, with `rpi3b` as the always-on node
that carries LAN traffic and doubles as the exit node. Then retire ZeroTier.

**Non-goals:** exposing anything to the public internet (no Funnel, no
`*.ts.net` in `autogroup:internet`), replacing mDNS/Avahi on the LAN, running
Headscale (that is §10's exit drill, not this plan), making Tailscale SSH the
only way into a host (§7).

---

## 1. Why this, and what it costs

The reason this works with no public IP is that **the coordination server and the
DERP relays are Tailscale's**, not ours. There is nothing to keep online, nothing
to port-forward, and no always-on box required *for the network itself* — which is
exactly the property Nebula/Headscale/Innernet do not have (they need one
reachable `ip:port`; see the discussion that produced this plan). An always-on
Pi is still needed for *routing into the LAN* (§7), just not for connectivity.

| What we get | What we pay |
| --- | --- |
| No public IP, no VPS, no port forward, no rendezvous to run | Metadata to a US vendor: device names, addresses, routes, who talks to whom. **Not** content — see next row. |
| Content is WireGuard end to end; DERP relays forward ciphertext they cannot read | An account/provider that can lock us out (§3.1) |
| MagicDNS, subnet router, exit node, ACLs, `tailscale ssh`, `tailscale serve` | Free tier limits and a personal/non-commercial licence |
| Clients are BSD-3 and in nixpkgs; the control plane has a BSD-3 reimplementation (Headscale) | The control plane is proprietary and the free tier is a promise, not a contract |

Free-tier numbers as read from `tailscale.com/pricing` on **2026-10-14**: free
forever for personal use, **unlimited user devices**, **up to 6 users**, **3 ACL
groups**, **50 tagged resources**, non-commercial only. Re-check before relying on
them — free tiers do change (ZeroTier's went from 25 devices to 10, which is why
this plan exists).

**Why the lock-in is acceptable:** the client, the protocol and the data plane are
open, and Headscale + its embedded DERP can replace the control plane with the
same clients. So the failure mode we are betting on is "a weekend of Headscale",
not "re-image every device". §10 keeps that drill on the list rather than just
asserting it.

---

## 2. Constraints (from this repo, not invented)

| Constraint | Where it comes from | Consequence for this design |
| --- | --- | --- |
| `networking.firewall.enable = false` on both NixOS hosts | `hosts/homeserver-edt/networking.nix`, `hosts/rpi3b/networking.nix` | There is **no host firewall** in the path. The tailnet ACL is the only access control, so it is load-bearing, not decoration. `services.tailscale.openFirewall` is a no-op here. |
| Transmission RPC binds `0.0.0.0:9091` with `rpc-whitelist-enabled = false` and no auth | `hosts/homeserver-edt/services.nix:35-38`; the `transmission_4` comment in `darwin/configuration.nix` | Advertising the whole LAN hands every tailnet device an unauthenticated torrent RPC. This is the single biggest hazard of subnet routing here → **advertise `/32`s, not the `/24`** (§3.5). |
| Cockpit `:9090`, homepage `:80`/`:8082`, nginx, jellyfin all listen on the LAN | `hosts/homeserver-edt/services.nix` | Same hazard, lower stakes. Decide destinations per ACL, not per subnet. |
| `homeserver-edt` sleep behaviour; `rpi3b` is the always-on box | `AGENTS.md` §server quick facts, `hosts/rpi3b/default.nix` | A subnet router and an exit node must be awake → they live on `rpi3b`. Do not make the homeserver the router. |
| Avahi on the homeserver has already been broken once by address churn: `ipv6 = false` with a comment about `host-name conflict` and commit `fa8a598` (ZeroTier reflection) | `hosts/homeserver-edt/networking.nix` | Adding `tailscale0` (which carries a stable `fd7a:…` address) is exactly the class of change that triggered this. Verify, and plan `services.avahi.denyInterfaces = [ "tailscale0" ]`. |
| Explicit `networking.nameservers = [ "1.1.1.1" "8.8.8.8" ]` + `nssmdns4/6` | same file | Tailscale wants to own DNS on the host (MagicDNS `100.100.100.100`). **Settled per host in §3.6:** `--accept-dns=false` on both NixOS hosts, so the last writer stays NetworkManager's dispatcher. |
| sops exists **only** on the homeserver: `modules/nixos/sops.nix` hardcodes `../../hosts/homeserver-edt/secrets.yaml`, `rpi3b` imports no sops module and has no secrets file | `modules/nixos/sops.nix`, `flake.nix`, `hosts/rpi3b/default.nix` | An auth key cannot simply go in "the" secrets file. Either the Pi logs in interactively (§5.2, recommended), or sops is wired to the Pi first (recipe: `plans/vaultwarden.md` §4.4). |
| `rpi3b` is aarch64, built on the homeserver through qemu-user and deployed with `nixos-rebuild --target-host` | `hosts/rpi3b/install.md`, `flake.nix` comment | Verification has to use that path, and `tun` must exist on the Pi's kernel (`nixos-hardware` raspberry-pi-3) — check, don't assume. |
| `sink-pi` is a **split flake** (`sink-pi/flake.nix`, private `sink` input), deployed by `scripts/sink-pi-switch.sh` | `flake.nix` comment, `hosts/sink-pi/README.md` | Optional membership (§5.6) is a change to that flake + its scripts, not to this one. |
| ZeroTier is enabled **only** on `rpi3b` (`smart-access-rds`, `1c33c1ced0f6e11c`); the homeserver's block is commented out | `hosts/rpi3b/networking.nix`, `hosts/homeserver-edt/networking.nix` | The migration is smaller than it looks, but the ZT address is currently the *only* remote path to the Pi, so it must not be removed first (§7). |
| Docs name ZeroTier as the remote path | `AGENTS.md:10,241,244`, `hosts/rpi3b/install.md:52`, `hosts/rpi3b/networking.nix` header | Decommissioning is a docs change too (§5.7). |

---

## 3. Decisions

### 3.1 ❓ Which identity provider owns the tailnet

| Option | Verdict |
| --- | --- |
| **GitHub** (the account already used for this repo) | **Recommended.** 2FA is already enforced there, no extra mail dependency, and the login is a thing the user already protects. |
| Google / Microsoft | Fine, but adds a second identity that can lock you out of the *network*. |
| Email (magic link) | Weakest; the mailbox becomes the master key for every host. |
| Passkey-only / hardware key on the chosen account | Strongly recommended whatever is chosen: this one login is the root of trust for every machine in the house. |

Note the asymmetry: losing this account means no *new* device can join, but
existing nodes keep their keys and keep talking (the control plane just can't be
updated). Rotate/keep recovery codes accordingly.

### 3.2 ❓ Names

* Tailnet name — appears in every MagicDNS FQDN (`rpi3b.<tailnet>.ts.net`) and in
  TLS certs if we ever use `tailscale cert`. Choose it once, deliberately.
* Machine names — `tailscale up --hostname=<name>` defaults to the OS hostname,
  which is already good here (`homeserver-edt`, `rpi3b`). The Macs collide unless
  renamed (`Edwards-MacBook-Max` etc. are long) → **decided 2026-11-05:
  `mb-<model>-<user>`**. The first is `mb-max-edt` (`tailscale set
  --hostname=mb-max-edt`, no sudo, survives rebuilds — the name lives in
  Tailscale's state, not in Nix; MagicDNS `mb-max-edt.tailb2aa4b.ts.net`).
  Follow the pattern for `mb-air-edt`, `mb-pro-edwardtaylor`.
* MagicDNS short names work only while unambiguous — two Macs named `mac` would
  break it.

### 3.3 ❓ Tagging and key expiry

| Option | Counts against | Key expiry default | Verdict |
| --- | --- | --- | --- |
| Untagged (auth key with no `--advertise-tags`) | "user device" (unlimited on the free plan) | ~180 days for user devices (verify in console) | Fine for Macs and the phone. |
| `tag:server` | one of the 50 tagged resources | disabled by default | **Recommended for `homeserver-edt` and `rpi3b`** (2 of 50), both because servers should not silently drop off after 180 days and because ACLs then read `dst: ["tag:server:*"]` instead of naming users. |

A tagged auth key can only create tagged nodes (the flag and the key must agree),
and tagged nodes have no owning user — so the ACL must grant access to them
explicitly. ❓ Confirm both expiry defaults in the admin console, then **disable
key expiry by hand** for anything left untagged that must stay reachable
(otherwise the failure appears months later, at the worst time).

**Measured 2026-12-13 (the expiry default, and why this is now urgent):**
`homeserver-edt` enrolled untagged, and `tailscale status --json | jq -r '.Self
.KeyExpiry'` → `2027-06-10T21:00:37Z`, i.e. **180 days** from enrolment. Nothing
warns you at the halfway point; the node simply stops answering one morning. Two
ways out, in order of preference:

1. **Tag it** (`sudo tailscale up --advertise-tags=tag:server`). This re-registers
the node — the old entry must be **deleted in the console first** (or the tag
applied with a tagged auth key), and the `100.x` address changes, so anything
pinned to the old address is updated at the same time. Tagged nodes have expiry
disabled.
2. Disable expiry by hand in the console (*Machines ▸ … ▸ Disable key expiry*) if
tagging has to wait — unmanaged console state, which is why it is second.

The Macs and the phone should stay untagged and expiring: they are user devices,
re-auth is a tap, and an unbounded key on a laptop is worse than a re-login.

### 3.4 ❓ macOS client: nix-darwin module or the GUI app

| Option | Pros | Cons |
| --- | --- | --- |
| **`services.tailscale` from nix-darwin** (`modules/services/tailscale.nix`) | Declarative; runs nixpkgs `tailscaled` under launchd; writes `/etc/resolver/ts.net` for MagicDNS; `overrideLocalDns` available (with an assertion that DNS is set in the console). | CLI only (`sudo tailscale up`); one daemon for the whole Mac; the module lands in the **shared** `commonModules` path, so it would enrol *all three* Macs unless gated (§5.4). |
| Brew cask / App Store app | Menu-bar UX, easy "use exit node" / "accept routes" toggles, standard macOS network extension. | One more non-Nix thing; login through the GUI; App Store version self-updates outside Nix. |

⚠️ **Do not mix them.** Both use the `com.tailscale.tailscaled` launchd label and
a system extension/`utun`. If the App Store app is already installed on a machine,
option (b) is the only sane choice *for that machine*.

Recommendation: (b) for the laptop that roams and (a) for the Nix-managed ones,
recorded per host in `darwin/configuration.nix`'s `extraModules` rather than shared.
❓ Which Macs are actually enrolled — all three, or just the primary?

### 3.5 ❓ What the Pi advertises: `/32`s, not the `/24`

| Option | Effect | Verdict |
| --- | --- | --- |
| Advertise `192.168.1.0/24` | Every tailnet device can reach every LAN service: transmission RPC (no auth!), cockpit, homepage, jellyfin, SMB, AirPlay… | **Rejected for now.** It turns "my phone is on the VPN" into "my phone can drive the LAN". |
| Advertise `/32`s for the hosts that must be reachable (`192.168.1.<homeserver>/32`, the printer, …) | ACLs can then be per-destination and per-port; the unauthenticated services stay off the tailnet unless named. | **Recommended.** Slightly more config, vastly better default. |
| No routes at all (tailnet only reaches the machines running Tailscale) | Simplest and safest; LAN-only services (jellyfin to a TV, AirPlay) are unreachable from off-site. | Acceptable fallback if §3.7 work is more than is wanted now. |

Either way: `rpi3b` needs `useRoutingFeatures = "server"` (that is what turns on
`net.ipv4.ip_forward`), `extraUpFlags = [ "--advertise-routes=…" ]`, the routes
**approved in the admin console** (advertising is not enough), and clients need
`--accept-routes`. Exit node: `--advertise-exit-node` on the Pi plus
`--exit-node=rpi3b` on the client (or the admin toggle).

Throughput reality check: the Pi 3B is 100 Mbit ethernet / 2.4 GHz WiFi. It is a
router for *reachability*, not a daily exit node — use it to get to a printer or
an admin page, not to stream.

Also the reason to do this at all: with the LAN reachable, the `remote-pi` relay
(from the private-network discussion) can point at the tailnet address instead of
the public relay, which is the hardening that conversation ended on.

### 3.6 ✅ DNS: `--accept-dns=false` on the servers, MagicDNS on the clients

*(Answered 2026-12-13. The other half of the question — which resolver answers
on `homeserver-edt` if we ever want to resolve `*.ts.net` names — is §3.6.1 and
is still ❓.)*

`--accept-dns` only ever governs **the host's own resolver**. It says nothing
about inbound reachability: whether a Mac can `ssh` to `homeserver-edt` depends
on the *Mac's* setting (on, §3.4), which resolves the name to the server's
`100.x` and then connects. So the two ends can disagree, and here they do.

| Host | Setting | Why |
| --- | --- | --- |
| Macs, phone | accept DNS (default) | Names instead of `100.x`, and no mDNS off-LAN — that is the whole point of the tailnet for a laptop. |
| `homeserver-edt`, `rpi3b` | `--accept-dns=false` | Both publish mDNS (`nssmdns4/6`, Avahi) and both have a hostname-conflict history; the resolver here is the one part of the box with a track record of breaking. `100.x` is a fine address. |

What `false` costs on this box — measured 2026-12-13, not assumed:

* **No MagicDNS at all, not even FQDNs.** Probed 2026-12-13, first with the
  suffix quoted in §3.2 and then re-probed **after enrolment, with the suffix read
  off the box**: `tailscale status --json | jq -r .MagicDNSSuffix` →
  `tailb2aa4b.ts.net`, so the plan's quoted name was right, and
  `dig +noall +answer mb-max-edt.tailb2aa4b.ts.net @1.1.1.1` still returns
  **NXDOMAIN** (apex `ts.net` is dnsimple, with no `*.ts.net` delegation), so no
  tailnet zone is published publicly. Tailscale's own answer to "can I skip
  MagicDNS" is a stub pointing at the resolver ("point `*.ts.net` queries at
  `100.100.100.100`"), not public DNS. Anything on the box that talks to a peer
  uses `100.x.y.z` (`tailscale status --json | jq -r '.Peer[].TailscaleIPs[0]'`).
* Tailnet split-DNS routes and search domains from the ACL do not apply (none
  defined yet; if §3.7 ever adds one, this decision has to be revisited).
* `100.100.100.100` is not in `resolv.conf`, so `getent hosts <peer>` fails and
  `tailscale status`'s *name* column is inert as a resolver — it is still a fine
  way to read the addresses.

What it leaves alone: routing and `--accept-routes`, the exit node, ACLs, key
expiry, `tailscale serve`/`cert` (DNS-01 goes through the API, not the local
resolver) — and, the point of choosing it, `/etc/resolv.conf` exactly as NM's
`dispatcher.d/02overridedns` writes it from `insertNameservers`:

```
nameserver 1.1.1.1
nameserver 8.8.8.8
nameserver 192.168.1.1                       # router, kept as DHCP fallback
nameserver fe80::e246:eeff:fe2b:9e20%wlp5s0  # RA
```

The alternative reads like a merge but is a fight: tailscaled wants to write
`resolv.conf`, while NM's dispatcher rewrites it on **every** NM event (DHCP
renew included), so the resolver would flip between `100.100.100.100` and
Cloudflare depending on event order. Address/DNS churn is the exact class of
change that renamed this host to `homeserver-edt-2.local` twice (`fa8a598`, and
the `host-name conflict` note in `hosts/homeserver-edt/networking.nix`).
Tailscale's FAQ scopes the overwrite narrowly — "only when MagicDNS is enabled
in the tailnet, `--accept-dns` is enabled, and there doesn't appear to be a DNS
manager running" — which is a second reason not to rely on it here: NM *is* a
DNS manager, so the outcome is ordering-dependent rather than declared.

⚠️ **The flag is prefs, not config.** The module can only pass it through
`extraUpFlags`, which nixpkgs applies **only when `authKeyFile` is set** — and
this host has none (the node key is one interactive `sudo tailscale up`). So a
later bare `sudo tailscale up`, or `tailscale set --accept-dns=true`, silently
restores the default. The record of intent lives in
`hosts/homeserver-edt/networking.nix`; the record of *fact* is:

```bash
tailscale debug prefs | grep -i corpsdns     # expect "CorpDNS": false
```

### 3.6.1 ❓ The resolver for `*.ts.net`, if names are ever wanted

MagicDNS keeps answering at `100.100.100.100` (`fd7a:115c:a1e0::53`) **even with
`--accept-dns=false`**, as long as it is enabled in the tailnet console — so a
narrow stub is possible without handing the resolver over. The question is only
which daemon owns the stub, because `resolv.conf` here is written by an NM
dispatcher script that would clobber anything it disagrees with.

| Option | Effect | Cost |
| --- | --- | --- |
| `services.resolved` + `networkmanager.dns = "systemd-resolved"`, then `~ts.net` → `100.100.100.100` as a split-DNS domain | `resolv.conf` → `127.0.0.53`; per-domain routing; everything else still `1.1.1.1`/`8.8.8.8` | **`insertNameservers` stops being the mechanism.** Its dispatcher script writes `resolv.conf` directly, so DNS intent has to move to `networking.nameservers` + resolved, and the per-link split domain needs a deliberate `resolvectl`/link config rather than a two-line diff. |
| `services.dnsmasq` on `127.0.0.1` with `server=/ts.net/100.100.100.100` | Same shape, one more daemon | Same clobber problem, plus NM still owns the file. |
| `--accept-dns=true` | Names just work | The fight above; rejected in §3.6. |
| Nothing: `100.x` addresses, or a single `/etc/hosts` line for the two peers that matter | Zero risk, zero moving parts | Names drift if an address ever changes; `/etc/hosts` is unmanaged state (rule 0). |

Verdict: **nothing today.** No process on this box needs a peer's *name*, and
this is the resolver that has already broken mDNS twice. If it becomes
necessary, land option 1 as one deliberate change with the §8 mDNS checks as the
gate — not a runtime `resolvectl dns` tweak, which the next NM event discards.

`services.avahi.denyInterfaces = [ "tailscale0" ]` stays regardless of which
way §3.6.1 goes: the tailnet address must never be announced on the LAN. Verify
with `journalctl -u avahi-daemon | grep -i conflict` (§8).

### 3.7 ❓ ACL policy

Sketch only — the real file lives in the admin console, which is itself a problem
worth naming: **the ACL is state outside this repo** (the thing AGENTS.md rule 0
exists to prevent). Mitigation: keep the authoritative copy in this repo
(`plans/tailscale-policy.hujson`, applied by hand) or wire Tailscale's GitOps
action later (§10). Sketch:

```jsonc
// policy — illustrative, not final, NOT the vendor's full syntax surface
{
  "tagOwners": { "tag:server": ["autogroup:admin"] },

  "acls": [
    // everything I own may reach the servers, on the ports that are meant to be used
    { "action": "accept", "src": ["autogroup:member"],
      "dst": ["tag:server:22,80,443,9090"] },
    // the /32 routes the Pi advertises: named individually, so a new LAN
    // service is *not* automatically reachable
    { "action": "accept", "src": ["autogroup:member"],
      "dst": ["192.168.1.<homeserver>:8082"] }
  ]

  // only if Tailscale SSH replaces the sshd path on the servers (§7)
  // "ssh": [{ "action": "accept", "src": ["autogroup:member"],
  //          "dst": ["tag:server"], "users": ["edeetee"] }]
}
```

Default is deny, so every service that must be reachable has to be named. With a
3-group budget on the free plan, keep the policy terse — one group
(`group:me`) plus tags.

### 3.8 Keep ZeroTier until the new path is proven

Additive first: both overlays up means two addresses per host and no conflict as
long as the ZT network and `192.168.1.0/24` do not overlap (❓ check — a ZT subnet
that overlaps the LAN makes advertised routes ambiguous and `ip route` a mess).
Remove ZT only after the off-site test passes (§8), and delete the network
membership in the console a week later, not on the same day.

---

## 4. Architecture

```
        phone (Tailscale app)      MacBooks (nix-darwin module or GUI app)
                     │                    │
                     └────────┬───────────┘
                              │   WireGuard, 100.x.x.x/10, E2E
                    ┌─────────▼──────────┐        coordination + DERP
                    │   Tailscale        │◀──────► (Tailscale-hosted, free tier;
                    │   control plane    │         relays cannot decrypt)
                    └─────────┬──────────┘
                              │
              ┌───────────────┴────────────────┐
              │            tailnet             │
   ┌──────────▼───────────┐        ┌───────────▼─────────────┐
   │ rpi3b  100.x.x.x     │        │ homeserver-edt 100.x.x.x│
   │ always on            │        │ sleeps when idle        │
   │ tag:server           │        │ tag:server              │
   │ useRoutingFeatures=  │        │ accept-dns = false      │
   │   "both" (forwards)  │        │ (mDNS + explicit DNS)   │
   │ advertises:          │        └─────────────────────────┘
   │   --advertise-exit-node
   │   --advertise-routes=192.168.1.<homeserver>/32
   └──────────┬───────────┘
              │  only the routes approved in the ACL/console
              ▼
      LAN 192.168.1.0/24  — transmission:9091 (no auth),
                            cockpit:9090, homepage:8082, jellyfin, SMB, printers
```

---

## 5. Implementation

### 5.1 New shared module — `modules/nixos/tailscale.nix` (sketch)

One module, both NixOS hosts, `role` picks behaviour. Imported from each host's
`default.nix` (not from `commonModules`, which would leak it into Darwin).

```nix
# modules/nixos/tailscale.nix — SKETCH
{ config, lib, pkgs, ... }:
let
  cfg = config.services.tailscale-edt;
in
{
  options.services.tailscale-edt = {
    enable = lib.mkEnableOption "Tailscale for the home lab";
    role = lib.mkOption {
      type = lib.types.enum [ "client" "router" ];
      default = "client";
      description = "router = subnet router and/or exit node (forwards packets)";
    };
    acceptRoutes = lib.mkOption { type = lib.types.bool; default = false; };
    acceptDns    = lib.mkOption { type = lib.types.bool; default = true;  };
    advertiseRoutes   = lib.mkOption { type = lib.types.listOf lib.types.str; default = []; };
    advertiseExitNode = lib.mkOption { type = lib.types.bool; default = false; };
    tags = lib.mkOption { type = lib.types.listOf lib.types.str; default = []; };
    # null on hosts without sops (rpi3b today): log in by hand instead — §5.2
    authKeyFile = lib.mkOption { type = lib.types.nullOr lib.types.path; default = null; };
  };

  config = lib.mkIf cfg.enable {
    services.tailscale = {
      enable = true;
      # "server"/"both" ⇒ net.ipv4.ip_forward = 1 (required to *serve* a route or
      # be an exit node); "client"/"both" ⇒ checkReversePath = "loose".
      useRoutingFeatures = if cfg.role == "router" then "both" else "client";

      # NOTE: extraUpFlags are applied by the module's tailscaled-autoconnect
      # unit ONLY when authKeyFile is set. Without it, these flags have to be
      # applied once by hand: `sudo tailscale up <same flags>`, and again
      # whenever they change. That is the whole reason to set authKeyFile.
      extraUpFlags =
        [ (if cfg.acceptDns then "--accept-dns" else "--accept-dns=false") ]
        ++ lib.optional cfg.acceptRoutes "--accept-routes"
        ++ lib.optional (cfg.advertiseRoutes != [])
             "--advertise-routes=${lib.concatStringsSep "," cfg.advertiseRoutes}"
        ++ lib.optional cfg.advertiseExitNode "--advertise-exit-node"
        ++ lib.optional (cfg.tags != [])
             "--advertise-tags=${lib.concatStringsSep "," cfg.tags}";

      authKeyFile = cfg.authKeyFile;
      # openFirewall is meaningless here: networking.firewall.enable = false on
      # both hosts. Set it anyway only if the firewall is ever turned on.
    };

    # Tailscale must not turn the homeserver's mDNS into a tailnet-wide
    # advertisement. Harmless where Avahi is absent (rpi3b).
    services.avahi.denyInterfaces = lib.mkIf config.services.avahi.enable [ "tailscale0" ];
  };
}
```

Gotchas baked into the sketch:

* `useRoutingFeatures` only sets sysctls; it does **not** pass the flags. The
  module docs say so explicitly ("you will still need to call `sudo tailscale up`
  with the relevant flags").
* `--advertise-routes` is inert until approved in the admin console. A route that
  looks configured and does nothing is the classic first-day failure.
* `authKeyFile` must point at a runtime path (`config.sops.secrets."…".path`),
  never a path in the nix store: the key would land world-readable in
  `/nix/store` and in git history if it ever got copied.
* `denyInterfaces` on Avahi is set from here rather than in `networking.nix` so
  the reason lives next to the thing that caused it.

### 5.2 `rpi3b` — the router

```nix
# hosts/rpi3b/networking.nix (sketch)
imports = [ ../../modules/nixos/tailscale.nix ];   # or add to default.nix's list

services.tailscale-edt = {
  enable = true;
  role = "router";
  tags = [ "tag:server" ];
  acceptDns = true;                 # nothing else on this box cares about DNS
  advertiseExitNode = true;
  advertiseRoutes = [ "192.168.1.<homeserver>/32" ];   # NOT /24 — §3.5
  # authKeyFile: see below
};

# tun must be available to tailscaled. nixos-hardware's raspberry-pi-3 module
# very likely provides it as a module that autoloads; verify (§8) before adding
# a redundant boot.kernelModules = [ "tun" ].
```

Auth key handling on the Pi — **no sops there yet**, so pick one:

| Option | Verdict |
| --- | --- |
| **A. Log in by hand once** (`sudo tailscale up --ssh? …` prints a URL; the node key then lives in `/var/lib/tailscale/tailscaled.state` and survives rebuilds) | **Recommended.** No secret in git, no sops prerequisite, no expiring key to rotate. Cost: after an SD-card re-image, log in again — which is an interactive act anyway. |
| B. `authKeyFile` pointing at a hand-placed `/etc/tailscale/auth-key` | Works, but it is unmanaged state and lives outside the repo — the thing rule 0 complains about. |
| C. Wire sops to `rpi3b` first, then use an auth key from `hosts/rpi3b/secrets.yaml` | Most reproducible (re-image → it just rejoins). Cost: the whole `plans/vaultwarden.md` §4.4 prerequisite (age key from the Pi's SSH host key, `.sops.yaml` rule, generalising `modules/nixos/sops.nix`). Do it if the Pi is re-imaged often. |

If A or C is chosen and `acceptRoutes`/advertise flags live in Nix, note that they
are only *applied* when the key is present (or by hand) — keep the flags in the
module either way so the intent is in git.

### 5.3 `homeserver-edt` — the sleeping client

```nix
# hosts/homeserver-edt/networking.nix (sketch)
services.tailscale-edt = {
  enable = true;
  role = "client";
  tags = [ "tag:server" ];
  acceptDns = false;        # keep 1.1.1.1/8.8.8.8 + nssmdns as they are (§3.6)
  acceptRoutes = false;     # it *is* the LAN; nothing to route to
  authKeyFile = config.sops.secrets."tailscale-auth-key".path;
};
```

* Add `tailscale-auth-key` to `hosts/homeserver-edt/secrets.yaml` and
  `sops updatekeys` it (AGENTS.md §8). The key is for a **tagged** node, so
  create it in the console with `tag:server`.
* The existing commented-out ZeroTier block in this file is deleted (§5.7).
* Verify Avahi afterwards: this is the host with the `host-name conflict` history.

### 5.4 Darwin

Preferred (declarative, if the CLI is acceptable):

```nix
# darwin/configuration.nix — applies to every Mac built from this file
services.tailscale.enable = true;
# MagicDNS works via /etc/resolver/ts.net (the module writes it). `overrideLocalDns`
# is NOT implemented on macOS-by-daemon, so leave it false and use MagicDNS names.
```

⚠️ This is `commonModules`-adjacent: as written it enrols **all three** Macs.
Gate it per host (`extraModules = [ { services.tailscale.enable = true; } ]` in the
`mkDarwin` call for the machines that should be enrolled) or accept the wide
default deliberately.

⚠️ If a Mac already has the Tailscale GUI/App Store app, do **not** also enable
this module (§3.4) — same launchd label, two daemons.

First login per Mac is interactive either way: `sudo tailscale up --accept-routes`
(or the app's login), then confirm `tailscale status`.

### 5.5 Phone

Install the official app, log in with the same identity, approve nothing else.
Two things to decide at that moment:

* Whether the phone gets `--accept-routes` (i.e. can reach the `/32`s) — that is
  the difference between "I can SSH to the Pi" and "my phone sits on the home LAN".
* Whether the phone is an exit-node client (battery cost; usually pointless).

This is also the device the `remote-pi` conversation was about: with the tailnet
up, point `remote-pi`'s relay at the tailnet address and the public relay
disappears from the trust path (that conversation's conclusion), which is a
strictly better version of the same trade.

### 5.6 `sink-pi` (optional, later)

Split flake (`sink-pi/flake.nix`, private `sink` input; deploy through
`scripts/sink-pi-switch.sh`, "whole repo mounted, built as
`git+file:///src?dir=sink-pi#…`"). Adding the module means editing that flake plus
the machine module, and building through the same container recipe — worth doing
only for a concrete need (SSH access to the instrument box, or a MIDI/OSC bridge
published to the tailnet). Deferred.

### 5.7 Docs and references to update when it lands

| File | Change |
| --- | --- |
| `AGENTS.md:10` ("zerotier also available") | → "Tailscale (tailnet) also available" |
| `AGENTS.md:232,241,244` (repo structure descriptions) | `networking.nix — hostname, avahi, ssh, firewall, tailscale`; `rpi3b — always-on agent host over Tailscale` |
| `hosts/rpi3b/networking.nix` header + the `services.zerotierone` block | replaced by the Tailscale module import + §5.2 config; the "authorize the node in my.zerotier.com" step disappears here |
| `hosts/rpi3b/install.md:52` | drop the ZeroTier enrolment step; add "log in to Tailscale once" if option A is chosen |
| `hosts/homeserver-edt/networking.nix` | delete the commented-out ZT block (**keep** the Avahi comment — it explains the `ipv6 = false` decision) |
| This plan | shrink to a "what we did and why" note, or delete (plans/README.md lifecycle) |

---

## 6. Operational notes

* **State:** `/var/lib/tailscale/tailscaled.state` holds the node key. It survives
  `nixos-rebuild`, `nix.gc` and rollbacks — so normal deploys never re-auth. An SD
  re-image or a factory reset does.
* **Auth keys expire** (default 90 days; reusable/non-expiring is a checkbox when
  creating one). An expired key only bites when something re-reads it (a re-image,
  or the autoconnect unit on a host whose state was wiped) — it will not take the
  node offline by itself. Set non-expiring + reusable if `authKeyFile` is used,
  and keep the key file root-only (`sops` renders `0400`).
* **Changing flags:** edit `extraUpFlags`, rebuild, and the autoconnect unit
  re-applies them *only if* `authKeyFile` is set. Otherwise it is `sudo tailscale up
  …` by hand, and the Nix file is documentation rather than enforcement — a reason
  to prefer `authKeyFile` on hosts that have sops.
* **Two overlays:** while ZT and Tailscale are both up, expect two extra
  interfaces and two sets of addresses. Check `ip route` and `ip -6 addr` rather
  than assuming; conflict here looks like "the change did nothing".
* **Tailscale brings IPv6** (`fd7a:115c:a1e0::/48`) to every node. On the
  homeserver this is exactly the churn that once broke Avahi (§2) → §3.6.
* **Do not use Funnel** (non-goal). `tailscale serve` on the tailnet is fine; the
  moment it is exposed publicly, the whole "no public surface" premise is gone.
* Tailscale SSH (§3.7) would make the control plane an authentication authority
  for shells. It is convenient, and it removes the sshd key path — but it is a
  decision, not a default.

---

## 7. Migration runbook

**Promote (additive — nothing is removed yet):**

1. Create the tailnet (§3.1), pick names (§3.2), create `tag:server` and a
   **tagged, non-expiring, reusable** auth key for the homeserver only.
2. `rpi3b` first (it is the always-on box and the current ZT-only host):
   deploy §5.2, `sudo tailscale up …` if option A, confirm `tailscale status` from
   the Mac and from a phone on cellular.
3. Approve the advertised route + exit node in the admin console.
4. ACL (§3.7) — including the negative test in §8 — **before** the homeserver
   joins, so the homeserver never appears with the permissive default policy.
5. `homeserver-edt`: add the sops secret, deploy §5.3, rebuild, confirm.
6. Macs (§5.4) and phone (§5.5).
7. Run the full §8 verification, including the off-site tests.
8. Only then: `services.zerotierone.enable = false` on `rpi3b`, deploy, and leave
   the network in the console for a week before deleting it. Update the docs (§5.7).

**Rollback:** every step above is additive until step 8. Before it, delete the
`services.tailscale-edt` blocks and the import, rebuild — ZeroTier was never
touched. After step 8, rollback = re-enable `services.zerotierone` and
re-authorise the node in the console (a reason to keep the network alive for a
week) *or* fix forward, since the tailnet path is independent of the ZT path.

---

## 8. Verification (must pass before committing / before removing ZeroTier)

```bash
# On the Mac, before commit:
nix flake check --no-build
git check-ignore plans/tailscale.md                    # empty output = will be committed
nix eval .#nixosConfigurations.rpi3b.config.services.tailscale.useRoutingFeatures
#   expect "both"
nix eval .#nixosConfigurations.rpi3b.config.services.tailscale.extraUpFlags
nix eval .#nixosConfigurations.homeserver-edt.config.services.tailscale.authKeyFile
#   expect /run/secrets/tailscale-auth-key — NOT a /nix/store path
nix eval .#nixosConfigurations.homeserver-edt.config.services.avahi.denyInterfaces
nix eval .#nixosConfigurations.rpi3b.config.boot.kernelModules   # is tun there?
nix eval .#darwinConfigurations.\"mb-max-edt\".config.services.tailscale.enable

# Build without root (AGENTS.md), then hand off:
nixos-rebuild build --flake .#homeserver-edt
nixos-rebuild build --flake .#rpi3b        # aarch64 via qemu-user
# then ask the user to run `nixup` / `nixrs` (sudo needs a TTY)
```

Post-deploy, per host:

```bash
tailscale status                       # node is up, correct name, no "expired" warning
tailscale ip -4                        # 100.x.y.z
sudo tailscale debug prefs | head -40  # RouteAll / ExitNode / Corplogin — the flags took
ip link show tailscale0
ip -6 addr show dev tailscale0         # the fd7a:… address the Avahi check is about
modprobe -n tun && lsmod | grep -c tun
journalctl -u tailscaled -n 50
```

Reference values from the first real enrolment, `homeserver-edt`, 2026-12-13 —
diff against these before believing a later failure:

```
Self       100.77.48.49 / fd7a:115c:a1e0::4b34:3032
prefs      RouteAll:false   CorpDNS:false   RunSSH:false
address    tailscale0 up; IPv4 100.x + the fd7a:… above
DERP       home is derp-5 (syd), 39ms; direct UDP to a LAN peer (192.168.1.31:41641)
avahi      0 "host name conflict" lines in the 30 min after enrolment
resolv     unchanged: 1.1.1.1, 8.8.8.8, 192.168.1.1, fe80::…%wlp5s0
KeyExpiry  2027-06-10 — untagged, so §3.3 applies
```

Two of those are deliberate, not defaults to "fix": `RunSSH: false` (sshd stays the
way in; `tailscale ssh` is a separate decision) and `RouteAll: false` (nothing
advertises a route yet — the Pi's `/32`s are §3.5, still unbuilt).

Tailnet-wide (from off-site — phone on **cellular**, Wi-Fi off):

```bash
tailscale ping rpi3b                   # direct or via DERP, both acceptable
ssh edeetee@rpi3b                      # or `tailscale ssh rpi3b` if enabled
curl -m 5 http://192.168.1.<homeserver>:8082   # the /32 route: must work
curl -m 5 http://192.168.1.<homeserver>:9091   # transmission: must FAIL (negative test, §3.5)
tailscale status --json | jq -r '.Self.KeyExpiry'   # not "null"/past for servers
```

DNS and mDNS, on `homeserver-edt`:

```bash
resolvectl status 2>/dev/null || cat /etc/resolv.conf   # accept-dns=false ⇒ still 1.1.1.1
tailscale debug prefs | grep -i corpsdns                    # expect "CorpDNS": false
                                                            # (a bare `tailscale up` resets it, §3.6)
getent hosts mb-max-edt.tailb2aa4b.ts.net                   # expect NOTHING: no MagicDNS here
                                                            # (suffix: §3.2, confirm with .MagicDNSSuffix)
tailscale status --json | jq -r '.Peer[].TailscaleIPs[0]'   # these resolve; names do not
journalctl -u avahi-daemon --since -10min | grep -i conflict   # must be empty
avahi-browse -a -t | head                                            # still publishes LAN-side
```

ACL and revocation drills (done once, deliberately):

```bash
# from a device that should be denied: expect a timeout, not a refusal
tailscale ping <a tag:server address not granted in the ACL>
# then, in the admin console, remove one device:
#   the device must lose access promptly; confirm the peer list drops on a server
tailscale status | grep -c <removed-device>    # expect 0
```

Then the repo rules: `git check-ignore` for new files, and commit to nix-conf
(runtime `tailscale up` state is ephemeral in intent even though the state file
persists — the flags must exist in Nix).

---

## 9. Phases

| Phase | Deliverable | Gate to move on |
| --- | --- | --- |
| 0 | §3 answered; tailnet created; `tag:server` defined; `rpi3b` on the tailnet (option A login); ZT still on | `tailscale status` from the Mac and from a phone on cellular; docs updated for the Pi only |
| 1 | ACLs landed (with the negative test), DNS decision applied per host, `denyInterfaces` set | A service not named in the ACL is unreachable; the ones named are reachable |
| 2 | `rpi3b` as subnet router (`/32`) and exit node, approved in the console | The `/32` test works and the transmission `:9091` test fails from cellular |
| 3 | `homeserver-edt` on the tailnet with a sops auth key | Reboot survives without re-auth; Avahi shows no conflict; `plans/tailscale-policy.hujson` (or equivalent) is in git |
| 4 | ZeroTier disabled on `rpi3b`; AGENTS.md + install.md updated; ZT network deleted a week later | Nothing in the repo still tells a reader to use ZeroTier |
| 5 | Optional: `sink-pi`; Headscale exit drill on a free ARM instance; `remote-pi` relay bound to the tailnet; MagicDNS names used in `docs`/aliases | The drill restores access with the vendor control plane removed |

**Rollback:** see §7 — additive until phase 4, and keep the ZT network alive a
week past it.

---

## 10. Open questions

1. ❓ Identity provider (§3.1) — and is there a hardware key on that account?
2. ❓ Names: tailnet name, and short hostnames for the Macs (§3.2).
3. ❓ Tagging: `tag:server` on both NixOS hosts, and what to do about key expiry on
   anything untagged (§3.3)? Confirm the expiry defaults in the console.
4. ❓ macOS: nix-darwin module or the GUI app, per Mac — and how many Macs are
   actually enrolled (§3.4)?
5. ❓ Routes: `/32`s, the whole `/24`, or no routes at all (§3.5)? If the whole
   LAN is wanted, do the transmission auth / cockpit origins work first.
6. ✅ ~~DNS policy (§3.6)~~ — settled: `--accept-dns=false` on both NixOS hosts,
   MagicDNS on the Macs and the phone. Still open: whether a `*.ts.net` stub is
   ever worth owning a resolver for on the homeserver (§3.6.1) — today's answer
   is no.
7. ❓ Does the ZeroTier network `smart-access-rds` overlap `192.168.1.0/24` (§3.8)?
   This decides whether the two overlays can coexist during the migration.
8. ❓ Should `rpi3b` get sops (option C in §5.2) so a re-image rejoins unattended?
9. ❓ Where does the authoritative ACL live — console only, a copy in this repo, or
   GitOps (§3.7)? A vendor-console-only policy is the one piece of this design
   that rule 0 cannot reach.
10. ✅ ~~Which MagicDNS suffix is in use?~~ — read off the enrolled box 2026-12-13:
    `tailb2aa4b.ts.net`, matching §3.2 and §8. §3.6's NXDOMAIN result was then
    re-probed with the confirmed name and still holds.
10. ❓ Tailscale SSH on the servers (replacing the sshd key path), or keep `sshd`
    as today and use the tailnet only for transport (§6)?
11. ❓ `remote-pi`: bind its relay/extension to the tailnet in this plan, or leave
    that to its own plan once the tailnet exists?

---

## 11. References

* `tailscale.com/pricing` — free-plan limits and the "free forever for personal
  use" wording; read 2026-10-14, **re-verify before relying on it**.
* nixpkgs module: `nixos/modules/services/networking/tailscale.nix`
  (`useRoutingFeatures`, `authKeyFile`, `extraUpFlags`, `openFirewall`,
  `interfaceName`) — the authority for §5.1.
* nix-darwin module: `modules/services/tailscale.nix` (`overrideLocalDns`,
  `/etc/resolver/ts.net`, the `com.tailscale.tailscaled` launchd label) — §3.4.
* Tailscale docs: *Subnet routers and exit nodes*, *ACLs*, *Key expiry*,
  *Reverse proxy / relays* (`tailscale netcheck`, DERP).
* `plans/vaultwarden.md` §4.4 — the sops-on-rpi3b recipe, if option C is chosen.
* Repo files this plan changes: `hosts/rpi3b/{networking,default}.nix`,
  `hosts/homeserver-edt/networking.nix`, `darwin/configuration.nix`,
  `modules/nixos/tailscale.nix` (new), `AGENTS.md`, `hosts/rpi3b/install.md`.
