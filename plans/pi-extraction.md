# Plan: give nix-conf the whole Pi system, keep the synth in the sink repo

**Status:** draft

**Rule:** `~/dev/nix-conf` owns the *box*; `~/dev/sink` owns the *instrument*. The test for
a borderline item is **who consumes it**, not what topic it is about.

That test settled the Bluetooth question. Bluetooth audio on that Pi exists for exactly one
consumer — the synth's speaker:

- `pcm.bt` in `asound.conf` is named `services.sink.audio`'s speaker
  (`services.sink.pi.bluetooth.speakerMac = "00:4B:12:F6:26:1E"`);
- the reconnect watcher's entire action is `systemctl restart sink.service`;
- `sink-tone bt` is the probe for it;
- nothing else uses it: AirPlay plays to `hw:0,0` (`services.airplay.outputDevice`), and the
  instrument itself defaults to the 3.5 mm jack (`audio.device = ""`, `alsa_device =
  "hw:0,0"`). The watcher is `false` by default, and A2DP costs 150–300 ms on a radio
  shared with WiFi — it is for listening back, not for playing. **And it is now switched
  off outright**: `services.sink.pi.bluetooth.speakerMac = null` in
  `hosts/sink-pi/default.nix`, which is the single guard the whole path is behind.

So: **AirPlay stays public** (a receiver that runs whether or not anything is being
synthesised), and **the whole Bluetooth seam stays private with the synth** (`nix/pi-sink.nix`,
unchanged). The shareable box plays out of the jack and over AirPlay, and loses nothing,
because nothing on it wants Bluetooth yet.

**Goal:** `~/dev/nix-conf` alone builds, deploys, images and flashes the Pi machine and the
build machinery. The sink repo keeps `services.sink`, the package, the Pi audio seam, the
diagnostics, and the appliance's settings.

**Non-goals:** changing what the Pi runs (an extraction: the deployed system must come out
byte-identical), and editing `~/dev/sink` while another agent is in it.

## 1. Inventory

| Piece | Lives in | Verdict |
|---|---|---|
| `hosts/sink-pi/default.nix` (the machine) | nix-conf | stays, minus the instrument block |
| `hosts/sink-pi/local.nix` (WiFi, placeholders) | nix-conf | unchanged |
| `modules/nixos/airplay.nix` | nix-conf | unchanged — already public, the model |
| `modules/nixos/sink-machine.nix` (box policy) | nix-conf | → `pi-machine.nix`, app-agnostic |
| `sink-pi/flake.nix`, `sink-pi/appliance.nix` | nix-conf | the overlay; the only private-input files |
| `scripts/sink-pi-{switch,image}.sh` | nix-conf | call into `~/dev/sink/nix/` → become shims |
| `nix/{switch,build-image,build-here,flash-sd,logs}.sh` | sink | **move** to `scripts/` |
| `nix/pi-sink.nix`, `nix/pi3-bt-460800.dts`, `nix/tone.py` | sink | **stay** (synth's audio transport) |
| `nix/module.nix`, `nix/packages/sink.nix` | sink | stay |
| `nix/direct-probe.py`, `nix/latency-accept.py` | sink | stay |
| `nix/hosts/`, `nix/nix-conf/`, `nix/local.nix`, `nix/authorized_keys.txt` | sink | duplicates — phase 4 deletes |

## 2. The couplings to remove

1. `sink-pi/flake.nix` has `inputs.sink`, so evaluating nix-conf's Pi config needs the
   private repo → the shareable system moves to `nixosConfigurations.pi` in the root flake,
   which imports nothing private.
2. `hosts/sink-pi/default.nix` carries a `services.sink { … }` block and
   `config.services.sink.package` in `environment.systemPackages` → move to
   `sink-pi/appliance.nix`.
3. `modules/nixos/sink-machine.nix` reads `config.services.sink.user` (sudo, autologin,
   `trusted-users`) and orders the boot report `after = [ "sink.service" ]` → `piMachine.user`
   and `piMachine.reportUnits`.
4. The scripts hard-code `--sink-repo`, `/src-sink`, `SINK_*` names and the `sink@` target →
   `PI_*` with the old names accepted.
5. `sink-pi/flake.nix` still lists `../modules/nixos/sink-machine.nix` → the host imports its
   own modules; the flake lists only what is overlay-specific.

After this, `git grep -n 'services\.sink\|edeetee/sink' -- ':!sink-pi'` is empty: the synth
appears in exactly one directory, which is what a sharer deletes.

## 3. Target layout

```
nix-conf (shareable except sink-pi/)            sink repo (private)
────────────────────────────────────            ──────────────────────────────
flake.nix                                       flake.nix
  inputs: nixpkgs, pi-nixpkgs (pinned)             nixosModules.sink    (services.sink)
  nixosConfigurations.pi   ← no private input      nixosModules.piSink  (unchanged seam)
  images.pi                                        packages.sink
  nixosModules.{piHost, piMachine}                 nix/module.nix
hosts/sink-pi/default.nix  ← machine + airplay     nix/packages/sink.nix
hosts/sink-pi/local.nix    ← wifi only             nix/pi-sink.nix      (BlueALSA, 460800,
hosts/sink-pi/authorized_keys.txt                    asound.conf, watcher, unit tweaks)
modules/nixos/pi-machine.nix ← was sink-machine    nix/pi3-bt-460800.dts
modules/nixos/airplay.nix    ← unchanged           nix/tone.py
scripts/pi-{switch,image,flash,logs}.sh            nix/direct-probe.py
scripts/lib/pi-build-here.sh                       nix/latency-accept.py
scripts/sink-pi-{switch,image}.sh ← shims
sink-pi/flake.nix     ← inputs: pi-nixpkgs, bluez-nixpkgs, sink
sink-pi/appliance.nix ← services.sink {preset, params, audio, midi} + speaker MAC
```

`nixosConfigurations.pi` is a complete headless Pi: WiFi, ssh, avahi, AirPlay to the jack,
zram + swap, governor, console autologin, the boot report, the trusted deploy user. It has no
synth and no Bluetooth audio, by the test above.

## 4. Decisions

| # | Decision | Chosen | Rejected, and why |
|---|---|---|---|
| 1 | Bluetooth audio | **stays private**, in `nix/pi-sink.nix` unchanged | making it a public `piBluetoothAudio` module leaves a module with no public consumer, and drags sink's stop semantics and a `restart sink.service` watcher into the shared tree |
| 2 | AirPlay | public, unchanged | it is a receiver that runs on its own; the model for "belongs to the box" |
| 3 | Where the overlay lives | `sink-pi/{flake,appliance}.nix` in nix-conf | a `github:edeetee/nix-conf` input in the sink repo adds a cross-repo pin and makes the private repo the source of truth for the box |
| 4 | `bluez-nixpkgs` | only in `sink-pi/flake.nix` | the A2DP fix is only needed for the synth's speaker; the public box needs no patched BlueZ and no extra input |
| 5 | `piMachine.user` / `reportUnits` | options, set by `appliance.nix` | hard-coding `"sink"` and `"sink.service"` in a public module is the coupling we are removing |
| 6 | Script names | generic `pi-*`; `sink-pi-*` kept as shims | breaks both READMEs and another agent's muscle memory otherwise |
| 7 | Appliance settings | `sink-pi/appliance.nix`, including the speaker MAC | `hosts/sink-pi/instrument.nix` would put `services.sink` inside the public host tree; the overlay directory keeps "delete this to share" to one place, and needs no write to the private repo |
| 8 | The standard system's tooling | `piMachine.{utilities,trimSdCard,immutableUsers}`, all default `true`: `less`/`curl`/`rsync`/`tmux` + a `pi-report` refresher, weekly `fstrim`, and `users.mutableUsers = false` | restoring `environment.defaultPackages` would drag in perl for a pager; `vcgencmd`, `ethtool`, `btop`, `nix-tree` and the hardware watchdog are deliberately out (each needs a decision, not just a line) |

## 5. Phases

### Phase 0 — baseline (read-only)

```bash
cd ~/dev/nix-conf/sink-pi
nix eval --raw .#nixosConfigurations.sink-pi.drvPath    # the equality gate
nix eval --raw .#images.sink-pi.drvPath
```

Both go in phase 2's commit message.

### Phase 1 — move the machinery in (additive)

New files plus the root `flake.nix`; `~/dev/sink` untouched, and the live overlay keeps
building from the old arrangement because `hosts/sink-pi` and `sink-pi/flake.nix` are not
touched yet.

- `scripts/lib/pi-build-here.sh` ← `nix/build-here.sh`; `SINK_*` → `PI_*`, old names honoured,
  `/src-sink` optional.
- `scripts/pi-switch.sh` ← `nix/switch.sh` as the real implementation: `--flake` defaults to
  the repo root, `--dir`/`--app-repo` optional, `--target` from `PI_TARGET`
  (`sink@sink-pi.local`), Docker volume `PI_NIX_VOLUME` (`pi-nix`); `--sink-repo`/`SINK_REPO`
  accepted as aliases.
- `scripts/pi-image.sh` / `pi-flash.sh` / `pi-logs.sh` ← the sink scripts, with the image
  output defaulting to nix-conf's `build/pi.img`; flashing stays read-only without `--write`.
- `modules/nixos/pi-machine.nix` ← a copy of `sink-machine.nix` with `piMachine.user` and
  `piMachine.reportUnits` replacing the two app references. The original stays until phase 2.
  It also carries the standard system's cheap tooling, which is landing **now** in
  `sink-machine.nix` so both the current host and the future `pi` get it:
  `utilities` (`less`, `curl`, `rsync`, `tmux`, `pi-report`), `trimSdCard` (`fstrim`
  weekly) and `immutableUsers` (`users.mutableUsers = false`). `profiles/minimal.nix`
  sets `environment.defaultPackages = [ ]`, which is why none of those four are there.
- Root `flake.nix`: `pi-nixpkgs` (`c508844…`), `nixosConfigurations.pi`, `images.pi`,
  `nixosModules.{piHost, piMachine}`. **No `bluez-nixpkgs`, no `sink`.**
- `scripts/sink-pi-{switch,image}.sh` → shims into `pi-*.sh` with `--dir sink-pi`.

### Phase 2 — flip the appliance

- `hosts/sink-pi/default.nix`: drop the instrument block, `config.services.sink.package` and
  the `bluez`/`bluez-alsa` debug packages; import `pi-machine.nix`.
- `sink-pi/appliance.nix` (new): that `services.sink { … }` block verbatim, the
  `bluez`/`bluez-alsa` packages, `piMachine.user = "sink"`, `piMachine.reportUnits =
  [ "sink.service" ]`, and the status-port firewall entry.
- `sink-pi/flake.nix`: drop `../modules/nixos/sink-machine.nix`, add `./appliance.nix`;
  `sink.nixosModules.piSink` and the `bluezPackage` line stay as they are.
- Delete `modules/nixos/sink-machine.nix`.
- Verify **drvPath equality** against phase 0.

### Phase 3 — prove the sharing story

```bash
git clone ~/dev/nix-conf /tmp/share && cd /tmp/share && rm -rf sink-pi
nix flake check --no-build
nix eval --raw .#nixosConfigurations.pi.config.system.build.toplevel.drvPath
nix eval --raw .#nixosConfigurations.pi.config.system.nixos.version   # 26.05.20260924.c508844
```

Then a user-run `./scripts/pi-image.sh` and a boot: WiFi, ssh, AirPlay, jack output, no
`sink.service`. Rewrite `hosts/sink-pi/README.md` around "what the box is" / "what the overlay
adds" / "how to delete it".

### Phase 4 — prune the sink repo (gated on the other agent, duplicates only)

Delete `nix/{switch,build-image,build-here,flash-sd,logs}.sh`, `nix/hosts/`, `nix/nix-conf/`,
`nix/local.nix`, `nix/authorized_keys.txt`; drop `nixosConfigurations.sink-pi` and
`images.sink-pi` from its `flake.nix`; point `nix/README.md` at
`~/dev/nix-conf/hosts/sink-pi/README.md`. **Keep** `pi-sink.nix`, the dts, `tone.py`,
`module.nix`, `packages/sink.nix`.

## 6. Verification

```bash
git grep -n 'services\.sink\|edeetee/sink' -- ':!sink-pi' -- ':!plans'   # empty
nix flake check --no-build                                              # root
cd sink-pi && nix flake check --no-build
nix eval --raw .#nixosConfigurations.sink-pi.drvPath                    # == phase-0 baseline
nix eval --raw .#nixosConfigurations.pi.config.system.build.toplevel.drvPath
nix eval --raw .#nixosConfigurations.pi.config.system.nixos.version     # 26.05.20260924.c508844
nix eval --json .#nixosConfigurations.pi.config --apply 'c: { fstrim = c.services.fstrim.enable;
  mutable = c.users.mutableUsers; report = c.environment.systemPackages != []; }'
nix eval --raw .#nixosConfigurations.sink-pi.pkgs.bluez.version         # 5.87 (overlay only)
git check-ignore hosts/sink-pi/local.nix scripts/pi-switch.sh           # empty
./scripts/pi-switch.sh --help && ./scripts/sink-pi-switch.sh --help
```

## 7. Risks

| Risk | Mitigation |
|---|---|
| Colliding with the other agent | phases 0–3 write nix-conf only; check `git status --short hosts/sink-pi scripts sink-pi` before phase 2; phase 4 waits |
| The public box cannot play to a Bluetooth speaker | true by design, and nothing on it wants to today. The seam is untouched in the sink repo, so the day it is wanted the options are still there — import `piSink` from the overlay and pass a speaker |
| A rename leaking into the closure | nothing is renamed: `piSink`, `services.sink.pi.*`, `sink-tone` and the unit name are untouched; drvPath equality gates it |
| Two locks (root, overlay) with different pins | the overlay's `pi-nixpkgs` must equal the root's; compare `nixos.version` on both configs (§6) |
| `nix flake check` now evaluates an aarch64-linux config at root | already true for `rpi3b`; evaluation only |
| Losing the tracked-placeholder trick for `local.nix` | no `path:` flake inputs anywhere; `--dir`/`git+file://` semantics unchanged |

## 8. Open questions

1. Should the public `pi` doc mention the Bluetooth seam at all (as "not included") or stay
   silent? A one-line pointer is honest and costs nothing.
2. `pi-nixpkgs` at the root means the server fetches a second nixpkgs (~1.5 GB store).
   Accept, or move `pi` to `pi/flake.nix` if that hurts.
3. If the Pi ever gets a second audio consumer (music playback, a second instrument), the
   seam's board half should be lifted into `modules/nixos/pi-bluetooth-audio.nix` then —
   as a real refactor with a real consumer, not speculatively now.
