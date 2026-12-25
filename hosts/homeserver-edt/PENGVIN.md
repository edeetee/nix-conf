# GTA VI on homeserver-edt (PengVIn) — state, decisions, follow-ups

PengVIn replaced **LarpXmem** (`larp-xmem` / `LarpXmem-x86_64.AppImage`) on
2026-12-22. Read `pengvin.nix` first: what Nix owns is commented there, next to
the code that implements it.

## What this is

`rad:z2K8fticzSEZb5PF9YDFk2GHY3V3b` — **PengVIn** ("The penguin supremacy"),
a native Linux loader/emulator for the Xbox Series build of the title. It is
**not** Wine/Proton: it loads the x86-64 PE directly (HLE of the console APIs)
and draws through a **patched Mesa RADV** it builds itself with
`pengvin setup`. Requirements: an AVX2 CPU (i5-10400F: yes) and AMD RDNA 2/3/4
(RX 6700 XT is RDNA 2; upstream says it is mostly tuned for RDNA 4). No custom
Proton or kernel patches are involved — ntsync, `steam-run` and the LarpXmem
env file are no longer used by this title.

The repo contains zero game files; they come from the installed repack.

## Where things live

| What | Path |
| --- | --- |
| Radicle checkout (source, `~/dev/PengVIn`) | `/home/edeetee/dev/PengVIn` — commit `2aba0df3a036` (0.3.1) at setup |
| Installed build | `/home/edeetee/.local/share/PengVIn/current/pengvin` (0.3.1, commit `2aba0df3a036`) |
| Build target dir (on HDD) | `/mnt/hdd/games/pengvin-target` (5.4 GB; `release/pengvin`) |
| Patched RADV + FSR deps (on HDD) | `/mnt/hdd/games/pengvin/deps` — `mesa-inst/`, `fsr4/`, `mesa/` (source+build), `venv/` |
| Launcher config | `~/.config/PengVIn/config.toml` — user-owned, like `~/.config/larp/linux.env` was; the launcher and the pause menu rewrite it |
| Game | `/mnt/ssd/larp/GTAVI/game` — TONIC USB SSD (exFAT, UUID `6762-9A9F`), mounted at `/mnt/ssd` by `pengvin.nix`; exe `game_scarlett_master.exe`, `shaders.rpf`, `data/ttdb/…` |
| Saves / shader cache / logs | `~/.local/share/PengVIn/saves`, `/mnt/hdd/games/pengvin/cache` (2.5 GB after the full shader compile — moved off the root NVMe on 2026-12-22, was `~/.cache/PengVIn`), `~/.local/state/PengVIn/runs` |
| Old LarpXmem AppImage | `~/Apps/LarpXmem-x86_64.AppImage` (left in place, no longer wired up) |

**Updating** is manual on NixOS (`pengvin install` writes a desktop entry that
bypasses the Nix wrapper, and the in-app updater embeds `install.sh`, which
wants rustup + Arch/FHS libraries and exits 12 with "Install Rustup first"):

```bash
cd ~/dev/PengVIn
# 1. sync from Radicle and verify the signed release (the installer's own check)
rad inspect --sigrefs rad:z2K8fticzSEZb5PF9YDFk2GHY3V3b   # delegate + signed-refs oid
# 2. build with the repo's pinned toolchain (flake devShell; CARGO_TARGET_DIR on the HDD)
CARGO_TARGET_DIR=/mnt/hdd/games/pengvin-target nix develop -c cargo build --release --locked -p pengvin
# 3. install (also prunes old versions and recreates ~/.local/share/applications/pengvin*.desktop)
nix develop -c /mnt/hdd/games/pengvin-target/release/pengvin install --source "$PWD"
# 4. `pengvin setup` after a driver change (see below)
```

The repo's own `install.sh` documents the full Radicle channel logic
(`--update`, `--unstable`); its build half is what the flake devShell replaces
here. `radicle-node` is in `packages.nix` and runs as a **user** service
(`systemd.user.services.radicle-node`, empty-passphrase identity created with
`rad auth --alias homeserver-edt`; keys in `~/.radicle/keys`).

## Setup done 2026-12-22

- `rad auth` + `rad node start` + `rad clone --seed z6MkoD4…ZN5YenP@hkm0b4ywrts.sn.mynetname.net:8776`
  → `~/dev/PengVIn` at delegate `z6Mkkqg…9oih`'s signed `main`, commit `2aba0df`
  ("# PengVIn 0.3.1").
- Built with the repo's flake devShell (rust 1.100.1), `CARGO_TARGET_DIR` on
  the HDD because the root NVMe has only ~14 GB free.
- `pengvin setup` → patched RADV (`mesa-26.3.1` + `patches/mesa.patch`, built
  from mesa-26.3.1) into `/mnt/hdd/games/pengvin/deps/mesa-inst` and the AMD
  FSR4 DLLs into `deps/fsr4`. The venv meson came from PyPI (`pip` in the
  project's own venv).
- `pengvin install --source ~/dev/PengVIn` → `~/.local/share/PengVIn/versions/2aba0df3a036-1a3b6458`.
- First boot verified: `pengvin run --precompile smart` reached the title
  (menu hooks logged, PresentX presenting at ~100 fps with the 10 ms cap,
  GPU work ~3.2 ms/frame), ran ~2 min, stopped with SIGTERM (`status=143`);
  Kodi (`kodi-tv.service`) and `airplay-nowplaying.service` were stopped for
  the test and restarted after. Shader cache 142 MB, total PengVIn disk use
  1.3 GB.

## Config decisions (`~/.config/PengVIn/config.toml`)

- `game = "/mnt/ssd/larp/GTAVI/game"` — the TONIC SSD copy (the old
  `/mnt/hdd/games/GTAVI` tree with symlinks into `~/.local/share/larp-ssd` is
  the older copy; `~/.config/larp/linux.env` pointed at TONIC too).
- `[title] console = "series-s"` — the same Series S choice the LarpXmem
  profile made for the 12 GB RX 6700 XT (also sets the graphics preset to
  `series_s` and the 7,776 MiB title memory).
- `[display] fullscreen = true` — TV is 1920x1080; output stays at the
  monitor's size (not raised to 4K).
- `[run] keep_free = "4G"` — **not** the 8G default: 15.6 GiB total RAM minus
  8G leaves the title ~5.5G (`MemoryMax`), under Series S's 7,776 MiB. 4G
  leaves ~9.6G; still stop Kodi/AirPlay/llama before playing on this 15.9 GiB
  box.
- `[run] precompile = "smart"` — only the shaders earlier runs recorded in
  `shaders/first-use.bin` (restricted to PengVIn's essential subset) are built
  before the title starts. Kept after the full compile below: `smart` is then
  a no-op start until a new shader is used, and the next launch prebuilds it.
  The 2026-12-22 first boot showed why `all` matters on a cold cache: the
  intro compiled **832 shader stages on the title thread** (0.5–2.8 s each,
  compiler `misses=347 missed_ms=187598` ≈ 3 min of stalls), which is the
  "black screen / freezes" that followed reaching the title.
- `[paths] deps = "/mnt/hdd/games/pengvin/deps"` — keeps the multi-GB patched
  RADV tree off the root NVMe.
- `[paths] cache = "/mnt/hdd/games/pengvin/cache"` — moved there 2026-12-22
  (was `~/.cache/PengVIn`, 410 MB, moved as-is). Root NVMe has only 14 GB
  free; the full shader store is 2.5 GB now and would not have fitted next to
  the Nix store. Saves/logs stay on the NVMe defaults.

## Shader precompile (2026-12-22)

Ran once, title closed (it holds `~/.local/state/PengVIn/run.lock`, exit 14
"one run at a time" otherwise — `pengvin gui` holds it too):

```bash
/run/current-system/sw/bin/pengvin shaders compile
```

Result: **58,843/58,843 jobs, 18,960 compiled, 30,342 cached, 0 failed, 833 s**
(49,302 pipelines from 27,907 shipped programs; store grew 410 MB → 2.5 GB).
It draws its own progress window (`pengvin shaders-progress`) on the TV —
that window is only spawned from the terminal reporter, which is why a
launch from `pengvin gui` showed no preloading at all.

**The wrapper re-asserts the binary's ELF interpreter** on every launch. The
binary comes from the repo's devShell, whose nixpkgs pin is newer than this
host's (glibc 2.44 vs 2.42), so its `PT_INTERP` is a store path outside the
system closure. On 2026-12-23 the boot-time `nix-gc` deleted it (6514 paths) and
`pengvin` failed before `main` with `cannot execute: required file not found` —
the install looked fine and `run.lock` was a red herring (it is an `flock`, a
leftover file with a dead pid blocks nothing). The wrapper now runs
`nix-store --add-root /nix/var/nix/gcroots/per-user/$USER/pengvin/<id>/glibc -r <glibc>`
first, which restores the path from `cache.nixos.org` if needed and roots it so
the next GC keeps it — `<id>` is the installed build, `basename $(readlink -f
~/.local/share/PengVIn/current)` (currently `versions/2aba0df3a036-1a3b6458`).
Roots are scoped to that build and every other build's roots are deleted on
each run, because `pengvin install` keeps old versions in `versions/`: a flat
per-package root set would grow with each update. If the add-root fails the cache
no longer has the path — rebuild via the recipe above.

The **patched RADV** in `deps/mesa-inst` has the same problem a step further out:
its RPATHs name ~19 store paths from the devShell (libdrm 2.4.134, expat,
libx11, wayland, gcc-lib, …) and all of them were collected in the same sweep.
`pengvin setup --dry-run` reported "the driver there needs libdrm_amdgpu.so.1,
which is gone" and `setup`/`run` would rebuild mesa from source to recover.
`scripts/pengvin-gcroot.sh` (run as edeetee on the server, no root) fetches and
roots every RPATH store path plus the binary's interpreter; re-run it after
`pengvin setup`, a PengVIn rebuild, or whenever a `--dry-run` mentions a missing
library. Both sets of roots live in
`/nix/var/nix/gcroots/per-user/edeetee/pengvin/<build-id>/` — the script and the
wrapper both prune the directories of older builds, and the legacy flat
`pengvin-*` roots are removed. A build id is
`basename $(readlink -f ~/.local/share/PengVIn/current)`.

**Run it through the Nix wrapper** (`/run/current-system/sw/bin/pengvin`),
not `~/.local/share/PengVIn/current/pengvin`: the raw binary fails with
`shaders: no Vulkan device` because the wrapper's `LD_LIBRARY_PATH` is what
supplies `libvulkan.so.1` (see `pengvin.nix`).

## Open follow-ups

1. **Resizable BAR is OFF right now, but it *was* on — the BIOS setting is being
   lost across long power-offs.** PengVIn refuses to be silent about it:
   `pengvin run --dry-run` warns "resizable BAR is off: the CPU reaches 256 MB
   of the card's memory, so the title's memory stays in system RAM, where it
   runs out and the GPU is lost within seconds of play."

   The journal gives the timeline (`journalctl -k -b <n> | grep '03:00.0: BAR 0'`):
   boots on Dec 13 20:51, 22:13 and Dec 14 06:58 all show BAR 0 as
   `0x4000000000–0x43ffffffff` with the bridge window `0x4000000000–0x440fffffff`
   (the 16G ReBAR the Dec 13 BIOS change produced). After a clean power-off at
   Dec 14 07:46 and **12 hours unplugged**, the next boot (Dec 14 19:52) already
   came up with `0xb0000000–0xbfffffff` (256 MB) and the window back under 4G;
   it then sat off for 8 days and today's boot is the same 256 MB. The RTC kept
   correct time across the outage, so the coin cell is at least marginal.

   **Suspect the CR2032 CMOS cell**, replace it, then re-apply Above 4G Decoding
   = Enabled, Re-Size BAR / C.A.M. = Auto, CSM = Disabled (ASRock B460M-ITX/ac
   P1.60). Verify on a warm boot *and* after a cold power-off:
   `head -1 /sys/bus/pci/devices/0000:03:00.0/resource` must start
   `0x0000000040000000 0x0000000440000000`. The 2026-12-22 boot reached the
   title menu at 100 fps anyway, but in-world play will lose the GPU within
   seconds until the 16G BAR is back. (The kernel does expose
   `resource0_resize` — supported sizes mask `0x7f00` — but resizing the BAR
   live needs Above 4G Decoding and root; fix the BIOS/battery, not that.)
2. **In-app updates don't work on NixOS** (see Updating above); the launcher's
   Update tab runs `install.sh`, which requires `rustup`. Either ignore it and
   use the manual recipe, or wrap a rustup shim if the updates become frequent.
3. **KDE/Steam entries**: `pengvin install` writes
   `~/.local/share/applications/pengvin.desktop` and `pengvin-title.desktop`
   with `Exec="~/.local/share/PengVIn/current/pengvin" …` — the raw binary,
   which cannot dlopen libvulkan/wayland without `LD_LIBRARY_PATH`. Those two
   files were rewritten to call the Nix wrapper (`/run/current-system/sw/bin/pengvin`),
   which wins over the system desktop item of the same ID. An update through
   `pengvin install` recreates them, so re-apply the rewrite (or delete the
   user files and let `pengvin.nix`'s desktop item win: it is the same ID and
   calls the wrapper).

   **Steam shortcut**: `scripts/pengvin-steam-shortcut.sh` rewrites the `Exe`
   field of the non-Steam shortcut in `~/.local/share/Steam/userdata/*/config/shortcuts.vdf`
   to the wrapper too (run with Steam closed — it rewrites the vdf on exit; the
   appid is stored in the file, so grid art stays valid). Even with that, the
   launch failed in the steamrt container with
   `/run/current-system/sw/bin/pengvin: line 17: nix-store: command not found`:
   the container's PATH is `/usr/bin:/bin`, so the wrapper now calls
   `nix-store` by absolute store path and only aborts if the interpreter is
   genuinely missing (the path was fine all along).
4. **Sound**: the title's audio goes through PengVIn's own ALSA/Pulse/PipeWire
   sinks (runtime libs are in `pengvin.nix`); the old LarpXmem PipeWire latency
   tuning in `AUDIO.md` still applies to the system, nothing new was needed to
   reach the menu.
5. **Controller**: Xbox pad on the Microsoft 2.4 GHz dongle → `/dev/input/js0`
   (same hardware as before); PengVIn's own `pengvin input` lists what it sees
   and its udev rules are at `mods`/`udev` in the source tree (not installed).
   Not exercised during setup.
6. **Disk**: root NVMe is at 93% (14 GB free). The old
   `~/.local/share/larp` (6.9 GB) and `~/.local/share/larp-ssd` (27 GB) are
   left over from LarpXmem and could be pruned once the TONIC copy is trusted;
   `nix-collect-garbage -d` would also help. Do not touch them blind — the
   `/mnt/hdd/games/GTAVI` symlink farm still points into `larp-ssd`.
7. Never deploy while the payload is mid-flight: a switch restarts
   `transmission`, and nixpkgs' unit does not autostart restored torrents.
   Transmission RPC is still wide open on the LAN (unchanged from LARP.md).

## System facts worth not rediscovering

- CPU i5-10400F (6c/12t, AVX2, single NUMA node); 15.6 GiB RAM; 9.3 GB swap.
- GPU RX 6700 XT 12 GB (Navi 22, RDNA 2); board ASRock B460M-ITX/ac, UEFI.
- TV: Sony over HDMI, 1920x1080, KDE Plasma Wayland session (`wayland-0`).
- `pengvin run` sets up the child as a transient user scope
  (`systemd-run --user --scope -p MemoryMax=… -p MemorySwapMax=2048M`), and
  `pengvin run --dry-run` prints every resolved key with its source — the
  fastest way to see what a launch will do without starting the title.
- `pengvin run --precompile off` skips the shader pass; `pengvin shaders rank`
  lists all ~28k programs of `shaders.rpf`; `pengvin bind --imports` / `census`
  map the PE without running it.
