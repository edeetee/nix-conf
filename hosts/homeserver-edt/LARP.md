# GTA VI on homeserver-edt (LarpXmem) — state, decisions, follow-ups

Read `larp.nix` first: every decision below is commented there, next to the code
that implements it. Then read the last unattended run:

```bash
ssh homeserver-edt.local 'tail -40 /mnt/hdd/games/larp-extract.log'
```

## What this is

`freaky-larp-group/freaky-larp` (GitLab) is an AMD/Linux performance fork of the
`larpcity/larp` compatibility layer. It runs the **Xbox Series build** of the
title on **stock RADV + stock Proton** — no custom Mesa or Wine patches. The
repo contains zero game files; they come from your own copy.

Naming: this host calls the game dir `GTAVI` and the launcher `larp-xmem` (the
fork's AppImage is `LarpXmem-x86_64.AppImage`).

## Where things live

| What | Path |
| --- | --- |
| AppImage | `/home/edeetee/Apps/LarpXmem-x86_64.AppImage` — 2.1.1, sha256 `f32a938b…802da6f42b` |
| Launcher | `hosts/homeserver-edt/larp.nix` → `larp-xmem` wrapper + KDE desktop entry |
| Launcher config | `~/.config/larp/linux.env` — seeded once by the wrapper, then user-owned |
| Game | `/mnt/hdd/games/GTAVI` (tmpfiles, `edeetee:users 0775`) |
| Caches / saves | `~/.cache/larp`, `~/.local/share/larp` — NVMe, deliberately not the HDD |
| Repack (source) | `/mnt/hdd/downloads/Grand Theft Auto VI [FitGirl XSX Repack]`, 158.3 GB |

**Updating the AppImage:** download the release, verify the published `.sha256`,
`chmod +x`, replace the file. No Nix change is needed — the wrapper's path is
stable. The runtime needs no extra system libraries on NixOS: it bundles its own
`libxcb-cursor` and `umu-run` (verified via `QT_QPA_PLATFORM=offscreen`).

## Decisions already made

- **The AppImage is not pinned in Nix** (`fetchurl` / `appimageTools.wrapType2`).
  The fork releases every few hours, so a pin is stale before it lands, and the
  published SHA-256 gives the same provenance for free. Do not re-add it without
  a reason.
- **`series-s` profile** on a 12 GB RX 6700 XT, with the **XSX stream budget
  (3000)** because the dump is a Series X build.
- **`PROTON_USE_NTSYNC=1`** plus the `ntsync` kernel module in
  `modules/nixos/steam.nix`. Without both, Proton falls back to esync/fsync.
- **`LARP_RESOLUTION=1080p`**, stated explicitly even though `series-s` already
  outputs `1920x1080` (only `series-x` is 4K). The presets are `4k`/`2160p`,
  `1440p`, `1080p`, `936p`, `720p`; the launcher's **F10 → Picture → Output
  Resolution** writes its own override, which wins over the seeded file.
- **Caches on NVMe, game on HDD**: 208 GB cannot fit the 59 GB NVMe, and the
  pipeline cache is random reads that a spinning disk does badly.

## System facts worth not rediscovering

- CPU i5-10400F (6c/12t, single NUMA node); 15 GB RAM; 9.3 GB swap on NVMe.
- GPU RX 6700 XT 12 GB (Navi 22). Board ASRock B460M-ITX/ac, BIOS P1.60, UEFI.
- Proton: 11.0 + Hotfix in `/mnt/hdd/SteamLibrary`, 10.0 + Experimental in `~/.steam`.
- Controller: Xbox pad on the Microsoft 2.4 GHz dongle → `/dev/input/js0`,
  prompts set to `xbox`. Switch Pro/8BitDo would need an optional `SDL3.dll`.
- `game_scarlett_master.exe` plus the `.rpf` set plus
  `data/ttdb/graphics/ttdb_graphics.ttpdf` at **exactly 34,411,776 bytes** is
  what the layer consumes; a short `.ttpdf` means a truncated install.

## Open follow-ups (measured, not guessed)

1. **Resizable BAR is OFF.** The card advertises up to 16 GB but the live BAR is
   `256M`, so the fork's default-on `LARP_REBAR_TAKEN` / `LARP_REBAR_BUFOBJ`
   paths fall back to staging copies. BIOS: Above 4G Decoding = Enabled,
   Re-Size BAR (ASRock: C.A.M.) = Auto, CSM = Disabled. Verify:
   `lspci -vv | grep -i "prefetchable.*size="`. Needs a reboot, so never
   mid-download; have a clear-CMOS plan.
2. **`scx_lavd` parked.** GPU runs at 95–99% utilisation, so the CPU is not the
   bottleneck and the gain would be frame-time consistency, not frame rate.
3. **Transmission RPC is wide open**: no auth, `rpc-whitelist-enabled = false`,
   binds `0.0.0.0`. Anyone on the LAN can delete downloaded data. Add a
   whitelist or auth if the LAN is not fully trusted.
4. **Kodi must not be running while playing** — 15 GB RAM and the game wants ~7.
5. Never deploy while the payload is mid-flight: a switch restarts
   `transmission`, and nixpkgs' unit does **not** autostart restored torrents.

## The unattended extraction (runtime-only, on purpose)

`~/bin/larp-extract.sh` as transient unit `larp-extract.service` polls the
torrent, starts it if it lands `Idle`, checks the `MD5/` list, runs `md5sum -c`,
refuses a non-empty target, runs the repack's own `setup.exe` silently via
`umu-run` + Proton 11.0, verifies the result against the file sizes above, and
exits. **It never powers the box off** — not on success, not on failure: that is
the owner's call, and a surprise shutdown costs a WoL round trip and hides the
result. (The `org.freedesktop.login1.power-off` polkit rule in `desktop.nix`,
commit `2fa9034`, is no longer needed by this script; it is harmless and stays.)

Two bugs bit the first run (2026-12-13 00:05), both fixed in the script:

- **`/TASKS=` was passed empty.** In Inno Setup an *empty* task list selects no
tasks (an absent parameter means the defaults), and this repack gates the
`fg-*.bin` payload on tasks. The installer therefore wrote only `unins000.exe`
and `_Redist/`, declared "Installation process succeeded" one minute in, and
left 2.0 MB in the target — while exiting `rc=0`, so only the post-check
(`game_scarlett_master.exe` missing) caught it. Do not re-add `/TASKS=`.
- **The MD5 check never ran.** The list is `MD5/fitgirl-bins.md5`, but the script
tested `-s "$SRC/MD5"` — true for a *directory* — then fed that directory to
`tr`, so the cleaned list was empty and it logged "no recognisable entries
(format?)". The list is QuickSFV format (`<hash> *..\fg-01.bin`), so it is now
normalised to `md5sum`'s `<hash>  fg-01.bin` with the repack dir as CWD.

It is a runtime artefact rather than a NixOS unit because AGENTS.md rule 9
forbids temporary modules that land on `origin/main`.

```bash
tail -f /mnt/hdd/games/larp-extract.log          # watcher
less /mnt/hdd/games/fitgirl-install.log          # Inno Setup's own log
XDG_RUNTIME_DIR=/run/user/1000 systemctl --user stop larp-extract   # abort (box stays up)
rm -f ~/bin/larp-extract.sh                       # remove entirely
```

The installer runs `/VERYSILENT`, so the log is thin while it works — the
reliable progress signal is the target growing (208 GB is the finished size):

```bash
ssh homeserver-edt.local 'du -sh /mnt/hdd/games/GTAVI; tail -n 3 /mnt/hdd/games/larp-extract.log'
```

Power-off permission is a polkit rule in `desktop.nix` (commit `2fa9034`,
action `org.freedesktop.login1.power-off` for `edeetee`), because a user unit is
not a login session and the NOPASSWD sudo rules grant `systemctl reboot`, not
`poweroff`.

## Launching

`larp-xmem`, or the **LarpXmem** entry in KDE. For controller navigation, add
`/run/current-system/sw/bin/larp-xmem` once as a Steam non-Steam game — that is
the path the gamepad actually drives, since `steam-on-demand.service` opens
Steam's gamepad UI.

## Deploying from the Mac — the gotcha that costs a cycle

The server's checkout is permanently **dirty**: `hosts/homeserver-edt/pi-agent/`
holds the pi agent's live state (`settings.json`, `sessions/`, `auth.json`,
`bin/`, `npm/`), so a plain `git pull --rebase` aborts with "You have unstaged
changes" — which is where `scripts/deploy-server.sh` stops.

```bash
ssh homeserver-edt.local 'cd ~/dev/nix-conf && git pull --rebase --autostash'
ssh homeserver-edt.local 'sudo -n "$(readlink -f "$(command -v nixos-deploy)")"'
```

Note the **resolved store path**: a bare `sudo nixos-deploy` does not match the
NOPASSWD rule (sudo matches the literal path, not the symlink).
