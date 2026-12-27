# AGENTS.md — Guidelines for AI agents (and humans) working on this repo

This is a live NixOS configuration deployed to `homeserver-edt` (NixOS 25.11, mDNS at `homeserver-edt.local`). Changes pushed
to `main` are pulled and rebuilt on the server. Be careful.

The nix-conf lives at `~/dev/nix-conf` on both the Mac and the server.
When running pi on the server, `cd ~/dev/nix-conf` first so it loads this file.

## Server quick facts
- SSH: `ssh homeserver-edt.local` (mDNS, zerotier also available)
- **The server must never sleep, and as of 2026-12-13 it doesn't.** Suspend is blocked
at two layers in `hosts/homeserver-edt/desktop.nix` (`services.logind.settings
.Login.IdleAction = "ignore"`, and `systemd.sleep.settings.Sleep.AllowSuspend`
/`AllowHibernation`/`AllowHybridSleep` = `"no"`). Live proof: `/etc/systemd
/sleep.conf` carries `AllowSuspend=no`, logind reports `IdleAction: ignore`, and the
journal has **zero** `PM: suspend entry` lines in the two most recent boots. It *was*
sleep-prone once — KDE Plasma's default idle-suspend, which dropped WiFi and made
Avahi rename the host `homeserver-edt-2.local` — and 76 historical `PM: suspend
entry` lines remain from that era. So if SSH times out or the name won't resolve,
it is **not asleep**: it is a bug (check the WiFi link, NetworkManager, and
`journalctl -u avahi-daemon | grep -i conflict`) and waiting for it to wake will
never help. This bullet claimed the opposite until 2026-12-13.
- Audio: see `hosts/homeserver-edt/AUDIO.md` — PipeWire, rtkit, Wine/Proton latency tuning
- Audio is HDMI out to Sony TV via Navi 21/23 GPU
- Steam launches via `steam-on-demand.service` (controller-triggered)
- AirPlay (audio + screen mirroring): see `hosts/homeserver-edt/AIRPLAY.md`
- Rebuild the fast way: **`nixup`** (see below)

### Server home page (port 80) — give new web services an icon and context

The portal at **http://homeserver-edt.tailb2aa4b.ts.net/** (nginx → `server-home`,
`hosts/homeserver-edt/server-home.nix`) auto-discovers every listening TCP port
that answers HTTP, so a new service shows up without touching config. To add
a name, emoji/icon, one-line description, group, path or URL override, use
the CLI (it edits `hosts/homeserver-edt/server-home/catalog.json`, which the
page reads live — no rebuild needed):

```bash
server-home-set --port 8090 --name "Property Search" --icon 🏠 \
  --description "Private Trade Me house-hunting map" --group Apps
server-home-set --port 8080 --hidden     # hide an API/noise port
server-home-set --list                   # what is catalogued
```

`--path /web` sets the page opened inside the service; `--url` overrides the
link (the only way to link a loopback-only service). Commit the catalog change
with the service that introduced it. Details: `hosts/homeserver-edt/server-home/README.md`.

### Deploying: `nixup` and `nixrs`

Defined as shell aliases **on the server only** (`hosts/homeserver-edt/packages.nix`),
so they have to be run there — not on the Mac, not over a non-interactive `ssh`
line (see the gotchas):

```bash
nixup   # git -C ~/dev/nix-conf pull   +   sudo nixos-rebuild switch --flake ~/dev/nix-conf/
nixrs   # just the switch, no pull (use when the tree is already up to date)
```

`nixup` also prints the commits it just pulled (`git log ..@{u}`), which is the
quickest way to see what is about to be deployed. Three things to know before
relying on it:

1. **The server checkout tracks `origin/main` exactly.** The old local-only
   commits (`flake.local`, the `secrets.yaml` edits) were folded into the repo on
   2026-12-24: `stremio-linux-shell` lives in `hosts/homeserver-edt/packages.nix`
   and the repo's `secrets.yaml` is the server's own encrypted file. `pull.rebase`
   is still `true` there. **Either checkout may commit and push** (changed
   2026-12-25 — the old "never push from the server, commits belong to the Mac"
   rule is gone): the server is a normal working copy now that its mutable
   pi-agent state is gitignored. Never force-update or reset the *other*
   checkout's branch, and on the server pull with `--rebase --autostash` before
   pushing, so a stray uncommitted edit rides along instead of aborting the pull.
2. **New user units are enabled but not started.** `nixos-rebuild switch` does
   not start units that are new for a *user manager that is already running* (it
   only does that on the next login/reboot), and `graphical-session.target` is
   long past by then. A service that was just added therefore sits `inactive
   (dead)` with an empty journal — which looks like a crash but is not. Fix after
   a deploy that added one:

   ```bash
   XDG_RUNTIME_DIR=/run/user/1000 systemctl --user start <unit>      # and/or
   XDG_RUNTIME_DIR=/run/user/1000 systemctl --user daemon-reload
   ```

   (This is why `nixup` alone was not enough for `shairport-sync`,
   `airplay-nowplaying` and `uxplay`.)
3. **`nixup` needs a TTY for sudo.** From an agent's non-interactive `ssh`, run
   the build half only — `nixos-rebuild build --flake .#homeserver-edt` (no root
   needed) validates and warms the store, then ask the user to run `nixup`.

### Deploying from the Mac

All three of these build *and* switch on the server. That is not a preference:
the Mac is aarch64-darwin with no x86_64-linux builder (`nix.linux-builder` is
off, `/etc/nix/machines` does not exist), so `--build-host` is mandatory and a
plain `nixos-rebuild switch --target-host …` fails at the build.

| From | Password | What it is |
| --- | --- | --- |
| `ssh -t homeserver-edt.local 'zsh -ic nixup'` | typed (TTY) | the server's own alias; `-t` is what gives sudo a terminal |
| `push-server` (Darwin alias) | prompted once, piped to remote sudo | `nixos-rebuild switch --build-host … --target-host … --ask-sudo-password`; the alias needs a `darwin-rebuild switch` on the Mac first, but the command itself works today |
| `./scripts/deploy-server.sh` | none | pushes, pulls as `edeetee`, pre-flights the sops secrets, then runs the NOPASSWD'd `nixos-deploy` — the one that works from scripts and agents |

The last two depend on `hosts/homeserver-edt/deploy.nix`, which is what grants the
passwordless rule, so the **first** deploy of that module has to go through
`nixup` on the server. Read the SECURITY note in that module before keeping it: a
NOPASSWD rule for something that installs a configuration out of a user-writable
directory is passwordless root for `edeetee`.

**The server's checkout is clean by design** (since 2026-12-25). The pi agent's
*state* under `hosts/homeserver-edt/pi-agent/` is gitignored (`sessions/`,
`auth.json`, `models-store.json`, `npm/`, `bin/`, `crashes.json`); only the
config files are tracked (`settings.json`, `models.json`, `AGENTS.md`, and the
symlinks to `home/pi-agent/`). `~/.gitconfig` is the shared `home/.gitconfig`
(per-host email in `~/.gitconfig.local`, applied by tmpfiles from
`hosts/homeserver-edt/gitconfig.local`). The one recurring diff is the shared
`home/pi-agent/settings.json`, where pi bumps `lastChangelogVersion` after an
upgrade — commit or revert that line, do
not treat it as permanent noise. If `git status` shows anything else it is
real work in progress. `nixup`'s pull and `deploy-server.sh` still use
`--rebase --autostash` as a belt-and-braces, or you can run the switch directly:

```bash
ssh homeserver-edt.local 'cd ~/dev/nix-conf && git pull --rebase --autostash'
ssh homeserver-edt.local 'sudo -n "$(readlink -f "$(command -v nixos-deploy)")"'
```

The second line needs the **resolved store path**: `sudo` matches the literal
command, so a bare `sudo nixos-deploy` does not match the NOPASSWD rule.

`deploy-server.sh` also runs a pre-flight: every `sops.secrets.<name>` declared in
the checkout must exist in `hosts/homeserver-edt/secrets.yaml`. sops-nix catches
that while *building* `manifest.json`, i.e. before anything is switched, so the
failure is harmless — but it costs a full evaluation and the message is opaque
(`the key 'x' cannot be found`).

## Critical rules

### 0. Always commit to nix-conf, not just the live server
Runtime changes (pw-metadata, systemctl edits, manual config files) are ephemeral —
they vanish on reboot or service restart. When debugging, it's fine to test live first,
but once you find what works, **always encode it in the nix-conf** and push.
Otherwise the fix is lost and the next agent (or reboot) starts from scratch.

**Exception — an imperative upstream install with a thin Nix shim is acceptable**
when the tool is only useful on one system (e.g. `homeserver-edt`'s GPU/game
stack) and upstream ships signed releases faster than a Nix pin can track
(PengVIn over Radicle is the model, see `hosts/homeserver-edt/pengvin.nix` and
`PENGVIN.md`). Pin nothing and rebuild nothing in Nix; instead:
- install the upstream build into `~` (`~/.local/share/<Tool>`, `~/dev/<tool>`) by
  its own documented recipe, and check it actually starts;
- let Nix own only what has to survive a rebuild or a wiped home: runtime libs /
  wrapper (`LD_LIBRARY_PATH` for dlopen'd Vulkan/Wayland/ALSA libs), desktop
  entries, user/systemd services, mounts, packages needed for updates (`radicle-node`);
- write the exact install/update recipe plus decisions and follow-ups into the host's
  `.md` (e.g. `PENGVIN.md`) and delete the module it replaces rather than leaving both;
- do not use this for shared modules (`modules/`), anything needing reproducibility
  or real secrets, or where an upstream build is not the point — when in doubt, the
  normal Nix package is still the default.

### 1. Directories with side effects
Some NixOS service modules create systemd-tmpfiles rules that silently chown/chmod
directories. Before setting a service's working directory, data directory, or
root path to an existing shared directory (like `/mnt/hdd`, `/home`, etc.),
**check the module source** for tmpfiles rules.

**Known offenders:**
- `services.filebrowser` — tmpfiles owns `settings.root` to the service user
  with mode `0700`. Never point this at `/mnt/hdd` or any shared mount.
  (See commit `e216ab4` for the incident where it broke Steam/games.)

If you must use a shared path, set `user` and `group` to match the existing
owner so the tmpfiles rule is a no-op, or use a dedicated subdirectory.

### 2. Verify before committing (not after)
**Always run `nix flake check --no-build` before committing.** This evaluates all
configurations (NixOS + Darwin), the formatter, and checks. Do not commit if it fails.

- After creating or renaming files, check they aren't blocked by `.gitignore`:
  ```
  git check-ignore <new-file>   # empty output = not ignored, good
  ```
- If a new file is gitignored, either update `.gitignore` or rename the file.
  (e.g. `hardware-configuration.nix` was globally gitignored, silently excluding
  the new `hosts/homeserver-edt/hardware-configuration.nix` from commits.)
- Verify specific config values with:
  ```
  nix eval .#nixosConfigurations.homeserver-edt.config.<path>
  ```
  e.g. `nix eval .#nixosConfigurations.homeserver-edt.config.boot.kernelParams`
- If adding a new service module, read the upstream module source first.
- Check for `tmpfiles`, `StateDirectory`, `WorkingDirectory`, and any chown/chmod
  behavior in the module.

### 3. Ports and binding
- Services that default to `127.0.0.1` won't be reachable from other machines.
  Check with `ss -tlnp` on the server after deploying.
- Services that default to `0.0.0.0` may need firewall rules.

### 4. Absolute vs relative URLs
- Homepage dashboard requires absolute URLs for service hrefs and widget URLs.
  Relative paths like `/jellyfin` cause NextJS `URL constructor` errors.
- Use the `host` variable (= `homeserver-edt.local`) for hrefs.
- Use `127.0.0.1` for widget URLs (server-side API calls).

### 5. Cockpit quirks
- Cockpit's `Origins` setting must include the exact origin the browser sends
  (scheme, host, port). Without it, WebSocket connections get 403.
- `AllowUnencrypted=true` is needed for plain HTTP access.
- The default NixOS module sets `Origins = https://localhost:9090` which blocks
  all non-localhost access.

### 6. Build-test cycle
- The server is at `homeserver-edt.local` (mDNS via Avahi).
- Deploy with **`nixup`** on the server (pull + switch); `nixrs` switches without
  pulling. Both are discussed, with their gotchas, under "Deploying" above —
  note in particular that **new user units need starting by hand**.
- Verify services start after rebuild: `systemctl is-active <service>`. User
  units need it twice: `XDG_RUNTIME_DIR=/run/user/1000 systemctl --user ...`.
- Check listening ports: `ss -tlnp`.
- Read logs: `journalctl -u <service> -n 50`, `journalctl --user -u <service>`.
- Validate a change without root first: `nix flake check --no-build`, then
  `nixos-rebuild build --flake .#homeserver-edt` (builds and warms the store).

### 7. Shared modules must work on all platforms
`modules/common.nix` is imported by both NixOS and Darwin configurations.
**Never add NixOS-only options to shared modules.** Examples of NixOS-only options
that will error on Darwin:
- `sops.*` (only available when `sops-nix.nixosModules.sops` is imported)
- `boot.*`
- `services.cockpit`, `services.jellyfin`, etc.

If a module needs platform-specific options, either:
- Put it in `modules/nixos/` (imported only by NixOS hosts)
- Guard it with `lib.mkIf`:
  ```nix
  sops = lib.mkIf config.services.cockpit.enable { ... };
  ```
- Add the equivalent Darwin module to the flake (e.g. `sops-nix.darwinModules.sops`)

### 8. Secrets (sops-nix)
- Secrets live in `hosts/homeserver-edt/secrets.yaml` (encrypted, and encrypted
  to the current `.sops.yaml` group: homeserver-edt + edeetee + macbook-max), so
  it can be edited from either machine:
  `sops hosts/homeserver-edt/secrets.yaml`, then commit and push on the Mac (or
  `./scripts/secrets-edit.sh` to edit the server's copy in place — see below).
- Access in NixOS config as: `config.sops.secrets.<name>.path`
- Age keys are derived from SSH host keys. To add a new host:
  ```
  nix-shell -p ssh-to-age --run "ssh-keyscan <host> | ssh-to-age"
  ```
  Then add the key to `.sops.yaml`, and run `sops updatekeys <file>` on a host
  that can already decrypt it. Editing an existing file *preserves* its
  recipients (they are read from the file's metadata), so `updatekeys` is only
  needed after `.sops.yaml` changes — verified against sops 3.12.2.

### Editing from a Mac

`secrets.yaml` is a normal tracked file again. Since 2026-12-24 the repo copy *is*
what the server builds from — 2 secrets, encrypted to homeserver-edt, edeetee and
macbook-max (the current `.sops.yaml` group) — so the Mac decrypts it directly:

```
sops hosts/homeserver-edt/secrets.yaml   # or --config .sops.yaml
```

Then commit and push; the server gets it with the next `nixup`. There is no
merge hazard because no branch or commit in flight carries a second version of
the file, and sops-nix reads the deployed working copy, which is the repo file.

`./scripts/secrets-edit.sh` remains for editing the server's copy in place
(fetch over ssh → edit → validate → commit on the server). Use it if the
server's file is ever changed out of band.

The laptop's age key was added 2026-10-14 (recipient `&macbook-max` in
`.sops.yaml`) and lives where sops actually looks on macOS:

```
~/Library/Application Support/sops/age/keys.txt
```

**Not** `~/.config/sops/age/keys.txt` — sops resolves the key file through Go's
`os.UserConfigDir()`, which on darwin is `~/Library/Application Support`. (The
server is Linux, so there the same convention *does* mean
`~/.config/sops/age/keys.txt`.) Setting `SOPS_AGE_KEY_FILE` also works if a
non-default path is ever needed.

### 9. Diagnose over ssh; a deploy is not a debugging tool

Questions about live state are answered by reading the box, not by changing it.
Everything below is read-only and costs one `ssh`, not a build:

```bash
ssh homeserver-edt.local 'journalctl -u <svc> --since "-30min" --no-pager -o cat'
ssh homeserver-edt.local 'systemctl show <svc> -p User -p PrivateUsers -p ProtectSystem'
ssh homeserver-edt.local 'stat -c "%a %u:%g %n" <path>; findmnt -no OPTIONS <path>'
ssh homeserver-edt.local 'timeout 10 ls <path>; curl -4 -m 10 -sS -o /dev/null -w "%{http_code}\n" https://<host>/'
```

- **Never add a temporary unit or module to run a command as another user.**
  That is a build + switch on a live box for what `sudo -u`, the service's own
  log, or its UI would answer. Worse, the commit lands on `origin/main`, so the
  next `nixup` installs it even if the deploy you meant to use it for was
  aborted — and removing it costs another cycle. (Happened: a `TEMP:` probe in
  `mac-share.nix` was committed, the deploy was interrupted, and the cleanup
  became a revert commit.)
- **When the answer is behind a permission boundary, ask for the one command.**
  `/var/lib/jellyfin` and `secrets.yaml` are 0700/root-only; `sudo -n -l` on the
  host grants NOPASSWD for exactly `nixos-deploy`, `efibootmgr`,
  `systemctl reboot` (and only its `--firmware-setup` argv, via the
  `reboot-to-bios` wrapper), and `reboot-to-windows`, so anything else needs the
  user — which is a message, not a config change.
- **The one real exception is a service's own sandbox** (`PrivateUsers`,
  `ProtectSystem`, mount namespaces), when you need to reproduce *its* view of
  the filesystem. Say why you need it, keep it to one deploy, and remove it in
  the same session.
- **Logs usually already answered it.** Jellyfin's `The specified path does not
  exist: /mnt/mac/Downloads` and `Library folder /mnt/mac is inaccessible or
  empty` named the exact path and failure with no privileged inspection at all.
- **A networking change can kill the deploy that applies it.** Deploys run over
  `ssh homeserver-edt.local`, and macOS prefers AAAA for that name, so disabling
  IPv6 mid-switch cut the deploy's own connection: the rebuild finished, the
  client sat until the 900 s tool timeout, and it looked like a hang. Before
  deploying anything that touches `networking.*`, either prove the current
  transport is IPv4 (`ssh -4 …`) or expect to reconnect and verify afterwards.
  The same class of thing applies to firewall and interface changes.

### 10. Spend limits on spawned agents

Every `pi` an agent starts — a cmux tab, a `bash &` watcher, a nested helper — gets
`PI_BUDGET_USD` on the spawn line, sized to the task (~$0.02 one-file fix, $0.05 normal,
$0.15+ multi-phase). The budget extension caps **one user request**, so a `pi -p` child's
whole run sits under that cap; a `/budget` set in the parent session is not exported. At
100% the child is told to finish and report, at 130% it is aborted — leave enough to report.

### 11. Nix store hits vs. paying for a download

`nix shell nixpkgs#pkg` resolves through the pinned system registry — the same
nixpkgs the system was built from — so anything already in the system closure is
an instant hit and anything else is a real download (Wine over the LAN took 15
minutes). Check before committing to a big one:

```bash
p=$(nix eval --raw nixpkgs#<pkg>.outPath); [ -e "$p" ] && echo warm || echo MISS
```

Prefer **`nixsh nixpkgs#pkg …`** over `nix shell`: `nixsh` (defined in
`modules/common.nix`) is `nix shell` plus a gc root for every ref it fetches, so
the daily `nix-gc` does not delete it and you do not re-download it tomorrow.
`keep-outputs = true` (also in `modules/common.nix`) roots the current system's
build closure for you. Cross-repo / global rules of this kind live in
`home/pi-agent/AGENTS.md`, which is symlinked to `~/.pi/agent/AGENTS.md` on
both the server and the Macs (the server's `~/.pi/agent` is a whole-dir symlink
to `hosts/homeserver-edt/pi-agent`, re-created on every switch by tmpfiles `L+`
in `hosts/homeserver-edt/pi-agent.nix`).

### 12. User files: shared by default, declared never hand-made

Anything under `~` that more than one host uses belongs in **`home/`** (or
`.config/` for XDG dirs), not in a host directory and not created by hand:

- **Shared by every host:** `home/.gitconfig`, `home/pi-agent/{settings,models}.json`,
  `home/pi-agent/extensions/*.ts`, `home/pi-agent/AGENTS.md`
  (→ `~/.pi/agent/AGENTS.md`, the user-level instructions pi applies in every
  repo), and the `.config/<app>` dirs.
- **How each host links them:** the Macs through `darwin/home.nix`
  (`mkOutOfStoreSymlink`, per-file or per-dir); the NixOS server through
  `systemd.tmpfiles.rules` `L+` in `hosts/homeserver-edt/pi-agent.nix`. Add a
  new shared file in `home/` → add its line in *both* places. Never hand-create
  a `~` symlink: a wiped home or a fresh clone would lose it and drift silently.
- **Whole-dir symlink convention** (keeps editing live, no rebuild): on the
  server `~/.pi/agent` *is* a symlink to `hosts/homeserver-edt/pi-agent/`, whose
  shared files are in-repo symlinks back to `home/pi-agent/`. Runtime state
  (`sessions/`, `auth.json`, `npm/`, `models-store.json`, `crashes.json`)
  stays untracked there.
- **Per-host values** go in a per-host file or an include: e.g. the git email
  is `~/.gitconfig.local` (copied by tmpfiles `C+` from
  `hosts/homeserver-edt/gitconfig.local`; the shared `.gitconfig` includes it
  last). Don't fork a whole shared file for one line.
- **Genuinely single-host things stay out of `home/`:** macOS apps (hammerspoon,
  karabiner, raycast, cmux extensions/skills), the local llama model gate, the
  rpi's `dsh`/`piq.sh`. They live in `darwin/`.

## Repo structure
```
flake.nix                  — inputs, outputs, all machine definitions

hosts/
  homeserver-edt/          — NixOS server config (split into concern-focused modules)
    default.nix            — entrypoint, imports sub-modules
    hardware-configuration.nix
    boot.nix               — kernel, loader, plymouth
    networking.nix         — hostname, avahi, zerotier, ssh, firewall
    desktop.nix            — display manager, plasma, bluetooth, power/sleep
    services.nix           — cockpit, transmission, homepage, nginx
    packages.nix           — system packages, fonts, users (pinned uid), shell (nixup/nixrs)
    mac-share.nix          — the Mac's SMB share as an on-demand cifs automount at /mnt/mac
    unified-remote.nix      — Unified Remote (phone → media keys), plus mpv-mpris
    pengvin.nix            — GTA VI via PengVIn (replaces the old LarpXmem/larp.nix)
    pi-agent/              — pi coding agent (deepseek models/settings); ~/.pi/agent
                             is a whole-dir symlink here (tmpfiles L+ in
                             pi-agent.nix), shared files link to home/pi-agent/
    AUDIO.md               — PipeWire/Wine latency notes; how the audio stack is tuned
    AIRPLAY.md             — AirPlay audio + screen mirroring + now-playing display
    TV-MEDIA.md            — casting to the TV, the phone remote, playing Mac files
    PENGVIN.md             — GTA VI via PengVIn: state, decisions, follow-ups
  rpi3b/                   — Raspberry Pi 3B, lean always-on agent host over zerotier
    default.nix            — entrypoint (minimal, no commonModules)
    hardware-configuration.nix — SD root by label (NIXOS_SD)
    networking.nix         — hostname, zerotier (smart-access-rds), ssh, wifi
    services.nix           — reserved for the deepseek harness module (TBD)
    packages.nix           — minimal packages, user
    install.md             — build sdImage on server → flash → deploy
  Note: rpi3b is built on the homeserver (aarch64 via qemu-user emulation),
  never on the Pi itself. Updates are nixos-rebuild --target-host over ssh,
  never a re-flash. See hosts/rpi3b/install.md.
  sink-pi/                 — Raspberry Pi 3B+, the sink MIDI instrument
    default.nix            — the machine: hostname, users, wifi, storage, instrument settings
    local.nix              — the WiFi network (placeholders committed, edited in place)
    authorized_keys.txt    — who may SSH in (sink + root)
    README.md              — two-repo workflow, deploy/image commands, design ownership
  Note: sink-pi is a SPLIT FLAKE: the configuration lives in sink-pi/flake.nix,
  which carries the private `~/dev/sink` input, while the top-level flake has no
  reference to it (Nix resolves every flake input for every evaluation, so an
  input at the top level would make homeserver-edt need the private repository).
  scripts/sink-pi-{switch,image}.sh pass `--dir sink-pi` to the sink container
  recipe (whole repo mounted, built as git+file:///src?dir=sink-pi#...). Builds
  happen on the Mac, never on the Pi. See hosts/sink-pi/README.md.

home/
  .gitconfig               — shared git config (per-host email in ~/.gitconfig.local)
  pi-agent/AGENTS.md       — global (user-level ~/.pi/agent) agent rules shared by the
                             server and the Macs
  pi-agent/settings.json   — shared pi settings (the Mac's; both hosts link it)
  pi-agent/models.json     — shared providers/models; apiKey resolves on either host
  pi-agent/extensions/     — extensions both hosts use: budget, compact-bash-call,
                             idle-compact

modules/
  common.nix               — shared config (shell, packages, aliases) for all machines
  nixvim/                  — nixvim config
  nixos/                   — reusable NixOS modules
    steam.nix
    kodi.nix               — Kodi as the TV UI (fullscreen in Plasma) + Steam Launcher addon
    samba.nix
    reboot-to-windows.nix
    amd-gpu.nix
    airplay.nix            — AirPlay: shairport-sync (audio), UxPlay (mirroring), now-playing UI
    airplay-nowplaying.py  — the fullscreen now-playing window that airplay.nix wraps
    check-mounts.nix       — guards against chown on shared mounts
    sink-machine.nix       — machine policy for running the sink instrument on a shared Pi
    arr.nix                 — nixarr (WIP)

lib/
  jj-tools/                — custom jj wrapper + tests

sink-pi/                   — split flake for the instrument box (see hosts/sink-pi)
  flake.nix                — inputs.sink (private) lives HERE, not at the top level
  flake.lock               — this box's own pin (nixpkgs nixos-26.05)

scripts/
  sink-pi-switch.sh        — deploy sink-pi: container build + delta copy to the Pi
  sink-pi-image.sh         — build the sink-pi SD image through the sink container recipe
  sd-card-in-qemu.sh       — copy a Pi SD card to an image and boot it in QEMU's raspi3b
                             (inspect/image/boot/all): the offline way to find out whether a
                             box that never appears on the network is even reaching
                             multi-user, since the kernel, init and extlinux.conf live on
                             the ext4 root macOS cannot read
  deploy-server.sh         — deploy homeserver-edt from the Mac: push, pull, sops pre-flight,
                             then the NOPASSWD'd nixos-deploy (no password prompt)
  secrets-edit.sh          — edit homeserver-edt secrets from a machine that isn't the server
  jellyfin-movie-import.sh — give Jellyfin movies it can name: rename release-style
                             downloads into a library it can match
  kodi-library-sync.sh     — keep Kodi's library in step with Transmission, no manual step
  qwen-loop.sh             — autonomous task-queue worker for the local llama.cpp endpoint
                             (design: plans/local-qwen.md)
  qwen-model.sh            — fetch the Qwen GGUF models onto homeserver-edt (runs on the server)
  Each file's opening comment is its usage block (`sed -n '2,12p' <script>`);
  only sd-card-in-qemu.sh parses --help, and deploy-server.sh with no arguments
  really does deploy, so read before running.

plans/                     — design docs for proposed (not yet built) changes
  README.md                — lifecycle + index of plans
  vaultwarden.md           — self-hosted Bitwarden (Vaultwarden), LAN-only, replicated

darwin/                    — macOS Darwin config (MacBooks); Mac-only user files too
.config/                   — shared dotfiles (ghostty, jj, jjui, kitty, zed): home-manager
                             whole-dir symlinks on the Mac, tmpfiles L+ on the server
.sops.yaml                 — sops-nix secret encryption config
```

## Variables available in configuration.nix
- `host` = `"${config.networking.hostName}.local"` (currently `homeserver-edt.local`)
- `config.networking.hostName` = `"homeserver-edt"`
- `lib.mkForce` — use to override module defaults that conflict
