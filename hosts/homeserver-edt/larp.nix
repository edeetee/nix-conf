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
# The launcher reads its settings from ~/.config/larp/linux.env. That file is
# seeded on first run and then left alone, so hand edits win over what is below.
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

    LARP_GAME_EXE = "/mnt/hdd/games/GTAVI/game_scarlett_master.exe";

    # 12 GB VRAM card -> the docs' `series-s` profile; the asset stream budget is
    # the Series X one because the dump is an XSX build.
    LARP_CONSOLE = "series-s";
    LARP_STREAM_BUDGET = "3000";

    # Xbox pad on the Microsoft 2.4GHz dongle (/dev/input/js0).
    LARP_PROMPTS = "xbox";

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

    # Seed the launcher's config once; afterwards the file is the user's.
    if [ ! -f "$cfg" ]; then
      mkdir -p "$(dirname "$cfg")"
      cat > "$cfg" <<'LARPENV'
${envLines}
LARPENV
    fi

    # The launcher reads both the file and the environment; exporting from the
    # same source keeps them from drifting.
    while IFS='=' read -r key value; do
      [ -n "$key" ] || continue
      export "$key=$value"
    done <<'LARPENV'
${envLines}
LARPENV

    exec "$app" "$@"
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
