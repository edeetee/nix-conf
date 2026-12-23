# GTA VI on homeserver-edt — handover, 2026-12-13 ~08:50 NZDT

> **Historical.** This is the Dec 13 extraction handover from the LarpXmem era;
> the title now launches under **PengVIn** — read
> `hosts/homeserver-edt/PENGVIN.md` for the current state. Kept for the
> extraction notes below (paths, the `unfit` diagnosis, the traps); `LARP.md`
> and `larp.nix` were deleted when PengVIn replaced them.

## State in one paragraph

**Nothing is installed.** `/mnt/hdd/games/GTAVI` holds 2.1 MB (uninstaller +
`_Redist`) from the wizard run at 08:48. The repack source is intact and
verified. **All three installer paths are now disproved** — silent, extractor,
and the click-through wizard — and the remaining route is `unfit` (step 2).

## All installer paths are disproved

The wizard was opened on the TV at 08:44 (`fg-gui`, `umu-run` + Proton 11.0 on
`DISPLAY=:0`), clicked through by hand, and at 08:48:13 its own log ends the same
way the silent run did:

```
Filename: C:\users\Public\Desktop\Grand Theft Auto VI.lnk
Installation process succeeded.
```

with 2.1 MB in the target. So even the interactive wizard does not unpack this
pack on this Wine: FitGirl's `setup.exe` makes a null call right after loading
`ISDone.dll` (documented as failing in every Wine build tried, incl. Heroic
Wine 11.18, CrossOver 23.7.1, GPTK 3.0), the installer swallows it, and reports
success after its five unconditional files. `fitgirl-install.log` and
`fitgirl-gui.log` both show that identical tail.

## Ground truth

- Repack: `/mnt/hdd/downloads/Grand Theft Auto VI [FitGirl XSX Repack]` —
  `setup.exe` (7.3 MB), `fg-01..06.bin` (148 GB), `MD5/fitgirl-bins.md5`,
  `MD5/QuickSFV.EXE`, `Verify BIN files before installation.bat`.
- All six `.bin` volumes passed `md5sum -c` against `MD5/fitgirl-bins.md5` at
  07:28. The data is good; do not re-download.
- Torrent 10 (`Grand Theft Auto VI [FitGirl XSX Repack]`) is 100%, seeding.
- `/mnt/hdd` had ~436 GB free; the finished tree is ~208 GB.
- `game_scarlett_master.exe` + the `.rpf` set + `data/ttdb/graphics/ttdb_graphics.ttpdf`
  at **exactly 34,411,776 bytes** is what the layer consumes. Anything less is a
  truncated install.

## Why the silent installer does not work (settled)

`setup.exe` **contains no game data**. `innoextract -l` on it lists only
`app/_Redist/{dxwebsetup.exe,QuickSFV.EXE,QuickSFV.ini,fitgirl.md5}` plus the
unpacker helpers (`ISDone.dll`, `unarc.dll`, `cls-srep_x64.exe`, `cls-magic2*`,
`razor.dll`, `facompress.dll`, `arc.ini`) and FitGirl's own UI/music
(`bass.dll`, `music.mp3`, `MusicButton.png` — that music is the "sirens" you hear
whenever setup.exe starts, it is not the game).

The 148 GB lives in `fg-*.bin` and is only unpacked by the wizard's
ISDone/CLS code path. Under `/VERYSILENT` that path never runs, so Inno installs
its five unconditional files, logs "Installation process succeeded", exits
`rc=0`, and leaves 2.0 MB. `/TASKS=` was **not** the cause (first theory, tested
and disproved). Silent/unattended install of this repack is simply unsupported.

Evidence: `/mnt/hdd/games/fitgirl-install.log` (two runs, both stop after
`_Redist`), `/mnt/hdd/games/larp-extract.log`.

## Why the headless extractor stopped too (diagnosed, not yet retried)

`fitgirl-extractor` (pisek, v0.2.1, `sha256 d4dbe676…d98054`) unpacks the pack
without the installer: it extracts the tools from `setup.exe`, patches the
`Global\` CLS namespace and calls FitGirl's own `unarc.dll`. Under
`wineWow64Packages.stable` (11.0) it indexes fg-01 correctly, then dies at the
first real file:

```
==> Unpacking fg-01.bin
    ... directories ...
    anim.rpf
    ERROR: archive data corrupted (decompression fails)
FAILED: fg-01.bin, fg-02.bin, fg-03.bin, fg-04.bin
```

`archive data corrupted (decompression fails)` here is **not** bad data (bins are
verified) but the codec helper failing. The matching upstream issue is
`0x031145/unfit` #7/#8: packs whose `arc.ini` runs programs **by bare name**
(`rpf.exe`, `ttp.exe`, `awc.exe`) fail every volume unless those programs are
staged next to the extractor — the failure lands on the first file that needs
one, which for GTA VI is `anim.rpf`. `unfit` implements that staging plus
post-install replay and verification against `_Redist\fitgirl.md5`.

The decisive retry is `unfit`, not `fitgirl-extractor` again.

## Paths

| What | Path |
| --- | --- |
| Game target (must be empty before a run) | `/mnt/hdd/games/GTAVI` |
| Installer's own log | `/mnt/hdd/games/fitgirl-install.log`, `/mnt/hdd/games/fitgirl-gui.log` |
| Silent watcher log | `/mnt/hdd/games/larp-extract.log` |
| Verbose extractor log | `/mnt/hdd/games/fg-v.log` |
| unfit log | `/mnt/hdd/games/unfit.log` |
| Extractor | `~/Apps/fitgirl-extractor/fitgirl-extractor.exe` |
| unfit | `~/Apps/unfit/unfit.py` |
| Runner scripts | `~/bin/fg-run.sh` (extractor), `~/bin/fg-unfit.sh` (unfit), `~/bin/fg-gui.sh` (wizard on :0), `~/bin/larp-extract.sh` (old silent watcher, never powers off now) |
| Launcher (already installed) | `larp-xmem`, config `~/.config/larp/linux.env` |
| Proton used | `/mnt/hdd/SteamLibrary/steamapps/common/Proton 11.0` |

## Units and how to stop them

All are transient user units, `systemd-run --user --collect`, cwd-independent:

```bash
XDG_RUNTIME_DIR=/run/user/1000 systemctl --user is-active fg-gui      # wizard on the TV
XDG_RUNTIME_DIR=/run/user/1000 systemctl --user stop fg-gui           # etc. for fg-unfit/… 
XDG_RUNTIME_DIR=/run/user/1000 journalctl --user -u fg-gui -n 30
```

**Nothing powers the box off any more.** `larp-extract.sh` was rewritten to never
call `systemctl poweroff`, by request.

## Next steps, in order

1. Run `unfit` — the only remaining path, and the one that implements the fix
   for the `anim.rpf` failure:

   ```bash
   nix shell nixpkgs#python3 nixpkgs#wineWow64Packages.stable nixpkgs#xorg.xvfb \
     nixpkgs#xdelta nixpkgs#innoextract --command bash ~/bin/fg-unfit.sh
   ```

   It clears the target itself, skips the bin re-hash (`--skip-md5`; verified at
   07:28), stages the bare-name codec programs, unpacks, replays post-install and
   verifies. It needs network on first use (downloads its pinned extractor into
   `~/.local/share/unfit`). The previous attempt was stopped while still on
   "downloading fitgirl-extractor 0.2.1" — that is expected, not a failure.
   Watch `/mnt/hdd/games/unfit.log` and `du -sh /mnt/hdd/games/GTAVI` (208 GB is
   done).
2. If `unfit` also fails on the same volumes, then FitGirl's codec programs are
   not the problem and the next move is a Wine build closer to the tested one
   (`wineWowPackages`, from source — see Traps), *not* another extractor run.
3. Verify the tree by hand, whatever produced it:

   ```bash
   du -sh /mnt/hdd/games/GTAVI
   find /mnt/hdd/games/GTAVI -maxdepth 3 -iname 'game_scarlett_master.exe'
   find /mnt/hdd/games/GTAVI -iname 'ttdb_graphics.ttpdf' -printf '%s %p\n'   # 34411776
   find /mnt/hdd/games/GTAVI -maxdepth 2 -iname '*.rpf' | wc -l
   ```
4. Only then launch: `larp-xmem` (or the KDE entry). First launch is slow (vkd3d
   pipeline caches are cold). Known follow-up: ReBAR is off in BIOS, see LARP.md.

## Traps

- `wineWowPackages` (the classic multilib Wine that `fitgirl-extractor` was
  tested against) is **not in the Nix cache**: `nix build --dry-run` says it will
  be built from source, and upstream deprecates it. Don't start it casually.
- `~/.local/share/fg-wine` must have `drive_c/windows/syswow64/kernel32.dll`
  before the extractor runs, or every launch dies with
  `could not load kernel32.dll, status c0000135` (rc=53). `wineboot` explicitly,
  then wait.
- `NoDefaultCurrentDirectoryInExePath` must be **unset** for Wine (agent shells
  set it); otherwise the codec helpers cannot be found at all.
- Proton's `files/bin/wine` is a shim that needs `/lib/ld-linux.so.2`; it only
  works inside umu/steamrt4. `umu-run` is the way to use Proton directly.
- The FitGirl wizard plays music as soon as it starts; that is `setup.exe`, not
  the game.
- Don't deploy nix-conf while this is running (a switch restarts transmission;
  restored torrents do not autostart), and no Nix change is needed for any of
  this work.

## Where the conversation ended

Session: `2026-12-12T18-06-40-048Z_01a26b6f-83af-7380-a761-7ffc47d3d2cc.jsonl`
(Mac, `~/.pi/agent/sessions/--Users-edeetee-dev-nix-conf--/`). Resume on the
server with the copy placed in the server's
`hosts/homeserver-edt/pi-agent/sessions/--home-edeetee-dev-nix-conf--/`:

```bash
cd ~/dev/nix-conf && pi --session --home-edeetee-dev-nix-conf--/<file>.jsonl
```

The last action was opening the wizard on the TV and watching it also install
nothing; everything before it is logs, not opinions.
