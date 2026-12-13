# LarpXmem (freaky-larp) — an AMD/Linux fork of the larpcity/larp compatibility
# layer that runs the Xbox Series build of the title on stock RADV + stock
# Proton, with no custom Mesa or Wine patches.
#
# The AppImage is deliberately NOT packaged here. The fork cuts a release every
# few hours (2.0.1 -> 2.1.1 in two days), so a `fetchurl` pin would be stale
# before it landed, and `appimageTools.wrapType2` buys nothing that the
# published SHA-256 does not: verify it once when downloading into ~/Apps:
#
#   curl -sSLO <r2>/releases/<ver>/LarpXmem-x86_64.AppImage{,.sha256}
#   sha256sum -c LarpXmem-x86_64.AppImage.sha256 && chmod +x LarpXmem-x86_64.AppImage
#
# What this module owns is what has to survive a wiped home directory or a
# rebuild: the launch environment, and a desktop entry so KDE shows it.
#
# The AppImage is *extracted* and run inside steam-run, not executed directly.
# Its bundled umu-run (1.4.4) drives steamrt4's pressure-vessel, which resolves
# /usr/bin inside the sandbox; NixOS's /usr/bin holds only `env`, so a direct
# launch dies with `bwrap: execvp true: No such file or directory` (verified
# 2026-12-13, both with the bundled umu and via the host's umu-launcher 1.4.0
# wrapper). steam-run supplies a real /usr and fixes it. The AppImage cannot be
# FUSE-mounted *inside* that env, so the tree is extracted once per AppImage
# hash under ~/.local/share/larp/appimage/<sha256> and AppRun is run from there;
# a fork update naturally lands in a new directory.
#
# The launcher reads its settings from ~/.config/larp/linux.env. That file is
# seeded on first run and then left alone, so hand edits win over what is below.
#
# Follow-ups, measured rather than assumed, deliberately not done yet:
#
#  * Resizable BAR: DONE 2026-12-13 (BIOS, ASRock B460M-ITX/ac P1.60: Above 4G
#    Decoding = Enabled, Re-Size BAR Support / C.A.M. = Auto, CSM = Disabled,
#    then a reboot). Verified: `lspci -v -s 03:00.0` reports the prefetchable
#    region as 16G where it used to be 256M, and the kernel log gained no new
#    warnings, so the fork's default-on LARP_REBAR_TAKEN / LARP_REBAR_BUFOBJ
#    paths no longer stage copies into D3D12_HEAP_TYPE_GPU_UPLOAD.
#
#    Size the win from the layer's own breakdown rather than from hope. The
#    pre-ReBAR in-world run measured `preparing` at 1.1-4.6 ms of 35-56 ms
#    frames, `small_send` 0.50-3.36 ms of that: a ceiling of ~3-9%, typical
#    ~3-4%, plus fewer upload hitches at streaming boundaries (the 246 ms and
#    1177 ms stalls landed exactly where big uploads arrive). It does NOT touch
#    `on the GPU` (9-28 ms) or the title's own waits, which is why 20 fps did
#    not become 60. Compare the same lines after the change with:
#      grep -a "preparing breakdown" ~/.local/share/larp/play.log
#    and remember that the first launch after the change re-warms the pipeline
#    caches, which are scoped by adapter and driver identity.
#
#  * Button prompts: not switchable, see the note where the (removed)
#    LARP_PROMPTS line used to be. Do not re-add it; the setting did nothing and
#    made a working launch look broken.
#
#  * A sched_ext scheduler (scx_lavd) is not worth trying yet. The GPU runs at
#    95-99% utilisation (the fork's own numbers), so the CPU is not the
#    bottleneck: the gain would be frame-time consistency, not frame rate, and
#    it would apply to Kodi/llama.cpp/transmission as well unless scoped
#    per-game. If it is ever tried: `services.scx.enable = true` plus
#    `services.scx.scheduler = "scx_lavd"`, one line and reversible, judged with
#    the in-game F9 overlay rather than by claim.
{ pkgs, lib, ... }:
let
  appimage = "/home/edeetee/Apps/LarpXmem-x86_64.AppImage";
  envFile = "/home/edeetee/.config/larp/linux.env";

  settings = {
    # Steam's Proton lives in the HDD library on this host, not under ~/.steam.
    PROTONPATH = "/mnt/hdd/SteamLibrary/steamapps/common/Proton 11.0";

    # ntsync is loaded by modules/nixos/steam.nix (boot.kernelModules). Without
    # this Proton never asks for it and falls back to esync/fsync.
    PROTON_USE_NTSYNC = "1";

    # The unpacked fitgirl tree keeps the executable one level down; a
    # hand-corrected linux.env cannot fix a wrong value here on its own, because
    # the loop below exports these settings over the file (see the note there).
    LARP_GAME_EXE = "/mnt/hdd/games/GTAVI/game/game_scarlett_master.exe";

    # 12 GB VRAM card -> the docs' `series-s` profile; the asset stream budget is
    # the Series X one because the dump is an XSX build.
    LARP_CONSOLE = "series-s";
    LARP_STREAM_BUDGET = "3000";

    # Output size. This is already what `series-s` picks (upstream: series-s =
    # 1920x1080, series-x = 3840x2160), so the line is an explicit statement of
    # intent rather than a change; the other presets are 4k/2160p, 1440p, 936p,
    # 720p. Supported non-native sizes are auto-patched for the UI render-target
    # pool, but render targets are still more VRAM than the console's own 1080p
    # budget accounts for, so do not raise this to reduce load. The launcher's
    # F10 -> Picture menu writes a different override at runtime.
    LARP_RESOLUTION = "1080p";

    # There is deliberately NO prompt/glyph setting here. `LARP_PROMPTS` was
    # invented in this file and no launcher version reads it: the 2.1.1 AppImage
    # contains no `prompt`/`glyph`/`dualsense`/`playstation` string in the
    # scripts it runs, and ~/.config/larp/linux.env (the launcher's own
    # persisted settings schema, which it rewrites) has no such key. The glyphs
    # are drawn by the title, and this dump is the Xbox Series build: its UI
    # asset db, game/data/ttdb/ui/ttdb_ui.ttpf, matches `Xbox` and matches
    # nothing for `playstation`/`dualsense`. PS4-style icons would need a UI
    # texture replacement for the XSX title, which neither the fork nor the
    # repack ships — the layer's only asset hook is LARP_SHADER_REPLACE.

    # Caches and saves stay on the defaults (~/.local/share/larp, ~/.cache/larp)
    # on the NVMe: the pipeline cache is ~6 GB of random reads, and the guest
    # game itself is the only thing that belongs on the spinning disk.
  };

  envLines = lib.concatStringsSep "\n" (lib.mapAttrsToList (k: v: "${k}=${v}") settings);

  larp = pkgs.writeShellScriptBin "larp-xmem" ''
    set -euo pipefail
    app=${lib.escapeShellArg appimage}
    cfg=${lib.escapeShellArg envFile}

    if [ ! -x "$app" ]; then
      echo "larp-xmem: $app is missing or not executable." >&2
      echo "larp-xmem: download LarpXmem-x86_64.AppImage into ~/Apps and chmod +x it." >&2
      exit 1
    fi

    # Extract once per AppImage build; see the header for why this is required.
    tree_root="''${LARP_APPIMAGE_TREE_ROOT:-$HOME/.local/share/larp/appimage}"
    sha="$(${pkgs.coreutils}/bin/sha256sum "$app" | ${pkgs.coreutils}/bin/cut -d' ' -f1)"
    tree="$tree_root/$sha"
    if [ ! -x "$tree/AppRun" ]; then
      echo "larp-xmem: extracting $(basename "$app") ($sha)..." >&2
      mkdir -p "$tree_root"
      tmp="$(mktemp -d "$tree_root/.extract.XXXXXX")"
      ( cd "$tmp" && "$app" --appimage-extract >/dev/null )
      rm -rf "$tree"
      mv "$tmp/squashfs-root" "$tree"
      rmdir "$tmp"
    fi

    # Seed the launcher's config once; afterwards the file is the user's.
    if [ ! -f "$cfg" ]; then
      mkdir -p "$(dirname "$cfg")"
      cat > "$cfg" <<'LARPENV'
${envLines}
LARPENV
    fi

    # The launcher reads both the file and the environment, and inside it the
    # environment usually wins — so a key the user has put in the file must NOT be
    # exported here, or hand edits would be silently overridden. That is how a
    # stale LARP_GAME_EXE survived a corrected config file once.
    file_keys=" "
    if [ -f "$cfg" ]; then
      file_keys="$file_keys$(grep -oE '^[A-Za-z_][A-Za-z0-9_]*=' "$cfg" | tr -d '=' | tr '\n' ' ') "
    fi
    while IFS='=' read -r key value; do
      [ -n "$key" ] || continue
      case " $file_keys " in *" $key "*) continue ;; esac
      export "$key=$value"
    done <<'LARPENV'
${envLines}
LARPENV

    # Gaming mode is parked (2026-12-13): modules/nixos/gaming-mode.nix is
    # committed but not imported, because its target/conflict/expiry logic has
    # not been reasoned through yet. So the launch does no mode switching at
    # all, and the local model is not stopped here either: stop `localLlm` by
    # hand before playing (it is `enabled`, so a reboot brings it back). On this
    # 15.9 GiB box the model is the difference between a game and an OOM kill,
    # and it holds VRAM the game wants; Kodi and AirPlay are owner-driven and
    # untouched either way.
    exec ${pkgs.steam-run}/bin/steam-run "$tree/AppRun" "$@"
  '';

  desktopItem = pkgs.makeDesktopItem {
    name = "larp-xmem";
    desktopName = "LarpXmem";
    genericName = "Game";
    comment = "AMD/Linux compatibility layer for the Xbox Series build";
    exec = "larp-xmem";
    icon = "applications-games";
    categories = [ "Game" ];
    terminal = false;
  };
in
{
  environment.systemPackages = [
    larp
    desktopItem
  ];

  # The installer writes ~208 GB into this directory as edeetee; it is a new,
  # dedicated path (never /mnt/hdd itself, and never /mnt/hdd/downloads, which
  # transmission's umask owns).
  systemd.tmpfiles.rules = [
    "d /mnt/hdd/games 0775 edeetee users -"
    "d /mnt/hdd/games/GTAVI 0775 edeetee users -"
  ];
}
