# MausBot (OpenMausBot) on homeserver-edt

Self-hosted AI bot server (upstream: https://github.com/milind-soni/OpenMausBot)
with web UI, iOS/Android app, bot identities/memory/skills and scheduled
automations. Installed imperatively from npm (like PengVIn and pi) behind a
thin Nix shim in `mausbot.nix` — no nixpkgs package exists.

## Profile (thin, gaming-friendly)

- `features.browser = false` — no Chromium per bot (~400 MB each saved).
- `localVm` capped at 1 instance / 2 GB / 5 min idle; never used unless a bot
  is asked to use a computer.
- `OMB_BOT_BOX=0` (no per-bot sandbox), `threads.maxConcurrentPerBot = 1`.
- DeepSeek API (`OMB_DEEPSEEK_API_KEY` from the existing sops secret) — remote,
  so no local model RAM and no Claude/Codex agent process per turn.
- systemd cgroup caps: `MemoryHigh=512M`, `MemoryMax=1G`, `MemorySwapMax=0`,
  `CPUWeight=20`, `IOWeight=20`, `Nice=5`. Idle expectation ~300 MB.
- Data on `/mnt/hdd/mausbot` (root is 92% full).
- Reachable only over Tailscale (`--tailscale`, port 8799); no public port.
  Server MagicDNS: `homeserver-edt.tailb2aa4b.ts.net`.

## First run

```bash
sudo systemctl start mausbot        # after deploy; new units are not autostarted
sudo -u edeetee mausbot-pair        # one-time link + code, prints pairing code
```
Open the link as edeetee to become admin. Pair the phone in the app:
**Settings → Devices → Add a device → Phone**, or `mausbot-pair --phone`.
Pairing/CLI needs the service running.

## Budget proxy

MausBot has an `openai-compatible` instance pointed at the local budget proxy
(`OPENAI_COMPAT_URL=http://127.0.0.1:8798`, model `deepseek-chat`) — select that
engine for bots that should see per-prompt budget injection and graceful stop.
The direct DeepSeek key/pi engine bypasses the proxy. Manage with `budget status`.

## No MausBot-server communication

`OMB_OFF_THE_GRID=1`, `OMB_TELEMETRY=0`, `DO_NOT_TRACK=1`,
`OMB_DAILY_CHECKIN=0`, `OMB_DISABLE_ANNOUNCEMENTS=1`, `OMB_UPGRADE_PROMPTS=off`,
`OMB_PHONE_PUSH=0`, `OMB_PHONE_RELAY=0`, `OMB_LICENSE_REFRESH=off`, and
`OMB_CONTROL_PLANE_URL=http://127.0.0.1:9` (dead local port — remove the line if
startup rejects it). Do **not** use `--tunnel` (Cloudflare) or the MausBot phone
relay. Email invites use MausBot's mail service unless you set
`OMB_SIGNIN_SMTP_URL`; add your own SMTP before inviting the partner by email.
The only outbound traffic left is the DeepSeek API. Update checks still come
from GitHub (no content goes out; set `OMB_UPDATE_CHANNEL` only if needed).

## Local fake email (people invites / sign-in codes)

Mailpit listens on `127.0.0.1:1025` (SMTP) and `127.0.0.1:8025` (web UI);
every code is caught locally in `/mnt/hdd/mausbot/mail/mailpit.db`. No external
mail service is involved. Allowed addresses live in `mausbot.nix`:
`edeetee@homeserver-edt.local` (Admin), `greta@homeserver-edt.local` (User).

1. Settings → People → type `greta@homeserver-edt.local`, role **User**, Invite,
   copy the link.
2. Read the sign-in code from the phone: `sudo -u edeetee mausbot-codes` (or
   tunnel the UI: `ssh -L 8025:127.0.0.1:8025 homeserver-edt.local`).
3. Send Greta the link + code; she opens it on her Tailscale-enrolled phone.

Change an address by editing the two `OMB_SIGNIN_*` lines in `mausbot.nix`.

## Phone-only setup (no desktop app / no computers)

Nothing in the service needs a desktop session: `--no-open` is headless, there
is no Chromium (`features.browser=false`), no desktop/VM unless a bot explicitly
asks for a computer (`localVm.maxInstances=1` minimum, `mode=shared`), and
`features.sharedComputers=false` stops other devices lending computers. Do not
use **Settings → Computers** / **Add a computer**.

To finish first-run from a phone (SSH client on the phone, e.g. Termius):

```bash
sudo -u edeetee mausbot-pair           # copy the link/code, open in phone browser
sudo -u edeetee mausbot-pair --phone   # code to pair the MausBot app (chat/approvals)
```

The phone browser link is the admin session; the app pairing gives chat +
approvals only (no settings).

## Partner / other people

MausBot has built-in multi-user accounts — there is no OS-level profile picker:

- **Settings → People** → enter their email, pick role: **Admin** (settings,
  AIs, keys) or **User** (chat + approvals), press Invite, send the link; they
  open it and type the code that arrives by email. Until the first invite the
  page says email sign-in isn't enabled — emails go through MausBot's account
  service by default; to keep it on this box set `OMB_SIGNIN_SMTP_URL` /
  `OMB_SIGNIN_SMTP_FROM` and `OMB_SIGNIN_EMAILS` / `OMB_SIGNIN_MEMBER_EMAILS`
  (see the docs' networking page). Ask the partner to pair their phone with
  **Settings → Devices → Phone** too (chat and approvals only).
- Bots live on the server; per-person visibility is documented at
  https://docs.openmausbot.com/docs/teams/who-sees-what — check it before
  sharing the server if bots should be private.

## Gaming / automations

Automations are schedule-driven by the running server; a run missed by less
than 12 h catches up on start, ≥12 h is skipped.

- `mausbot.service` refuses to start while `steam-on-demand` (user unit) is
  active (`ExecStartPre` guard, same idea as `localLlm`).
- To free the ~300 MB while playing: `sudo systemctl stop mausbot` before
  launching Steam and `sudo systemctl start mausbot` after (the cap already
  makes it harmless to leave running).
- Follow-up if that manual step annoys: add a `Conflicts=`/ExecStopPost hook on
  `steam-on-demand.service` (needs a privilege path to the system manager).

## Install / update / backups

```bash
sudo -u edeetee mausbot-update && sudo systemctl restart mausbot
```
Update at least every 90 days (apps expect a server younger than that).
Data: `/mnt/hdd/mausbot` (config.json, DB, bot work) — back it up with the HDD.

## Verify / debug

```bash
systemctl status mausbot
journalctl -u mausbot -n 50 --no-pager
sudo systemctl show mausbot -p MemoryCurrent -p MemoryPeak
ss -tlnp | grep 8799     # should be on the tailscale0 address
```
