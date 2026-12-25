# PengVIn — the replacement for LarpXmem (the old larp.nix / LarpXmem AppImage).
#
# PengVIn is not a Wine/Proton layer: it loads the Xbox Series build's x86-64
# PE directly (HLE of the console APIs) and draws through a patched Mesa RADV
# it builds itself with `pengvin setup`. Its source and signed releases live on
# Radicle (rad:z2K8fticzSEZb5PF9YDFk2GHY3V3b), so `rad` has to be on the box;
# the checkout is ~/dev/PengVIn and the installed build (managed by
# `pengvin install`, not by Nix) is ~/.local/share/PengVIn/current.
#
# Neither the source nor the binary is pinned in Nix, for the same reason the
# old LarpXmem AppImage was not: the fork releases every few days and a pin is
# stale before it lands. What Nix owns here is what has to survive a wiped home
# or a rebuild:
#   * radicle-node (packages.nix) and a user service for the node, so update
#     checks have a node to sync through;
#   * the `pengvin` wrapper: the installed binary NEEDs only libc/libm/libgcc
#     and dlopens libvulkan.so.1, wayland-client, X11, ALSA, PulseAudio,
#     PipeWire and fontconfig, so without LD_LIBRARY_PATH set it cannot start
#     from KDE or a shell (the upstream flake's own wrapper does the same);
#   * the TONIC USB SSD mount (moved here from the old larp.nix) — the game
#     lives there now, exFAT, at /mnt/ssd/larp/GTAVI/game;
#   * a KDE entry for the launcher. ~/.local/share/applications/pengvin.desktop
#     (written by `pengvin install`) has the same desktop ID and wins over this
#     one, so it is rewritten to call the wrapper too — see PENGVIN.md.
{ pkgs, lib, ... }:
let
  runtimeLibs = with pkgs; [
    alsa-lib
    fontconfig
    libglvnd
    libpulseaudio
    libx11
    libxcb
    libxcursor
    libxi
    libxkbcommon
    libxrandr
    pipewire
    vulkan-loader
    wayland
  ];

  pengvin = pkgs.writeShellScriptBin "pengvin" ''
    set -euo pipefail
    installed="$HOME/.local/share/PengVIn/current/pengvin"
    if [ ! -x "$installed" ]; then
      echo "pengvin: $installed is missing; build and install PengVIn (see PENGVIN.md)." >&2
      exit 1
    fi

    # The binary is built with `nix develop` in the upstream repo, whose nixpkgs
    # pin has a newer glibc than this host (2.44 vs 2.42), so its ELF interpreter
    # is a store path outside the system closure. nix.gc.automatic collected that
    # path at boot on 2026-12-23 and exec then failed outright ("cannot execute:
    # required file not found"). Assert it, re-fetching it from the binary cache
    # if it is gone, and pin it as a GC root so the next nix-gc leaves it alone.
    interp="$(${pkgs.patchelf}/bin/patchelf --print-interpreter "$installed")"
    glibc="''${interp%/lib/*}"
    # Roots are scoped to the installed build (`versions/<id>`), and roots of
    # every other build are dropped: `pengvin install` leaves old versions in
    # place, so a flat per-package root set would grow with every update.
    version="$(basename "$(readlink -f "$HOME/.local/share/PengVIn/current")")"
    roots="/nix/var/nix/gcroots/per-user/$USER/pengvin/$version"
    mkdir -p "$roots"
    find "/nix/var/nix/gcroots/per-user/$USER/pengvin" -mindepth 1 -maxdepth 1 -type d \
      ! -name "$version" -exec rm -rf {} + 2>/dev/null || true
    # nix-store by ABSOLUTE store path: Steam launches shortcuts inside the
    # steamrt container, whose PATH is /usr/bin:/bin, so a bare `nix-store`
    # fails with "command not found" and the whole launch aborts before main
    # (libGL.so.1 error earlier was the raw binary; this was the next one).
    if ! ${pkgs.nix}/bin/nix-store --add-root "$roots/glibc" \
      -r "$glibc" >/dev/null; then
      if [ -e "$interp" ]; then
        # The path is already there (and normally already a root from an
        # earlier launch or scripts/pengvin-gcroot.sh): don't block the game.
        echo "pengvin: warning: could not register a GC root for $glibc; launching anyway" >&2
      else
        echo "pengvin: the binary's ELF interpreter $interp is missing and could not be restored;" >&2
        echo "pengvin: rebuild and reinstall PengVIn (see PENGVIN.md)." >&2
        exit 1
      fi
    fi

    export LD_LIBRARY_PATH=${lib.makeLibraryPath runtimeLibs}''${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}
    exec "$installed" "$@"
  '';

  desktopItem = pkgs.makeDesktopItem {
    name = "pengvin";
    desktopName = "PengVIn";
    genericName = "Game";
    comment = "Run the Xbox Series build of the title on Linux";
    exec = "pengvin gui";
    icon = "pengvin";
    categories = [ "Game" ];
    terminal = false;
    startupWMClass = "pengvin";
  };
in
{
  environment.systemPackages = [
    pengvin
    desktopItem
  ];

  # ── Hot game data on the TONIC USB SSD ──────────────────────────────
  # The game is 213.6 GiB and the internal NVMe root has only ~15 GiB free, so
  # the streaming files live on the 512 GB USB SSD that the owner also uses as
  # a Mac/Windows media disk. exFAT is deliberate: the drive must stay portable,
  # and for this access pattern (large files, opened read-only in play) it costs
  # nothing measurable — no POSIX ownership, no symlinks, no journal.
  #
  # nofail + automount: if the drive is unplugged the box still boots, and the
  # game only fails when something actually touches a dangling link.
  # by-uuid, not by-label, so a second drive labelled TONIC cannot win.
  boot.supportedFilesystems = [ "exfat" ];

  fileSystems."/mnt/ssd" = {
    device = "/dev/disk/by-uuid/6762-9A9F";
    fsType = "exfat";
    options = [
      "nofail"
      "noatime"
      "x-systemd.automount"
      "x-systemd.device-timeout=10s"
      "uid=1000" # edeetee, pinned in packages.nix
      "gid=100" # users
      "umask=0002" # group-writable, matches the 0775 game dirs
    ];
  };

  # Keeps the Radicle node running so `pengvin`'s update check (and the
  # installer) can sync the signed release. The identity was made with
  # `rad auth --alias homeserver-edt` under an empty passphrase, so the node
  # needs no secret to start; keys live in ~/.radicle/keys.
  systemd.user.services.radicle-node = {
    description = "Radicle node";
    documentation = [ "https://radicle.dev" ];
    wantedBy = [ "default.target" ];
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    path = [
      pkgs.gitMinimal
      pkgs.radicle-node
    ];
    serviceConfig = {
      ExecStart = "${pkgs.radicle-node}/bin/radicle-node --force";
      Restart = "on-failure";
      RestartSec = 5;
    };
  };

  # The game dir's parent on the HDD holds the PengVIn build tree (target/ and
  # the patched RADV deps), so keep it owned by edeetee rather than root.
  systemd.tmpfiles.rules = [
    "d /mnt/hdd/games 0775 edeetee users -"
  ];
}
