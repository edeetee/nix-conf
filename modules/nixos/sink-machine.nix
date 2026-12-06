# What running the sink instrument asks of a Raspberry Pi host, stated once.
#
#   sink.nixosModules.piSink   what *sink on a Pi* needs: the 460800 Bluetooth overlay,
#   (the sink repository)      BlueALSA, the ALSA plugin path, the service tweaks.
# sink-machine.nix (this file)  machine-wide policy, as options whose defaults reproduce
#                              this box, so a shared Pi can run sink alongside other
#                              systems without two definitions of one option.
#   hosts/sink-pi/default.nix  this box: hostname, users, WiFi, storage, the instrument.
#
# The reference host in the sink repository is one machine, so it sets `boot.kernelParams`,
# swap, the console, sudo, SSH and the governor directly. A host that runs sink *and*
# something else must include the same behaviour without that becoming a takeover, hence
# options (or `mkDefault`) rather than an `imports` list. sink-pi is a split flake
# (sink-pi/flake.nix) so the private `sink` input never reaches the root flake;
# hosts/sink-pi/README.md records which item went where and why.
#
# The one deliberate `lib.mkForce` is `boot.kernelParams`: `console=ttyAMA0` comes from
# nixpkgs' sd-image-aarch64 and ttyAMA0 is the PL011 the Bluetooth chip talks on, so every
# printk line would be written into the HCI command stream. `kernelParams` merges, so the
# only way to drop an entry is to replace the list - hence NixOS' own defaults spelled out.
{ config, lib, pkgs, ... }:

let
  cfg = config.sinkMachine;
in
{
  options.sinkMachine = {
    enable = lib.mkEnableOption "the machine policy that running the sink instrument needs";

    wifiCountry = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "NZ";
      description = ''
        WiFi regulatory domain, emitted as the kernel's
        `cfg80211.ieee80211_regdom` parameter. The host has to state its country here,
        because replacing `kernelParams` makes this module own the whole list.
      '';
    };

    consoleAutologin = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        A passwordless shell on the local console, so a box with a broken network can be
        diagnosed with an HDMI screen and a keyboard instead of by pulling the card out.
        SSH is unaffected and stays key-only. A `mkDefault`.
      '';
    };

    passwordlessSudo = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Put the instrument's user in `wheel`, with sudo but no password: the privileged
        path a container-built deploy activates through. Without it, updating a running box
        means reflashing it. Turn it off on a box deployed to as root only.
      '';
    };

    zramSwap = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Compressed RAM swap; evaluating a NixOS configuration on a 1 GB board is the usual
        way to run out of memory.
      '';
    };

    swapFileSize = lib.mkOption {
      type = lib.types.nullOr lib.types.ints.positive;
      default = null;
      example = 1024;
      description = ''
        Size in MiB of `/swapfile`, ordinary swap on the SD card.

        Null by default: swap on flash is the worst write pattern a card can be given (random
        4 KiB pages over the medium), and `zramSwap` already covers what motivated it. A host
        that *builds* on the Pi sets `1024`; the sink-pi card died of exactly this wear
        (hosts/sink-pi/README.md). A host that builds elsewhere, or has a real swap
        partition, leaves it null.
      '';
    };

    garbageCollectDates = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = "daily";
      example = "weekly";
      description = ''
        systemd calendar for `nix.gc`, or null to collect nothing automatically.

        Daily rather than a desktop's `weekly`: the GC is a Pi's widest read pass over the
        store, and therefore the thing that notices a card going bad - it produced every
        `comm nix-collect-gar` ext4 error weeks before the sink-pi card died. Daily means
        damage is noticed daily. `garbageCollectOlderThan` decides what actually goes. See
        `fsHealth`.
      '';
    };

    garbageCollectOlderThan = lib.mkOption {
      type = lib.types.str;
      default = "14d";
      description = ''
        Passed to `--delete-older-than`. The SD-image store is a few GB, so this is about
        keeping generations (and rollback) rather than about space.
      '';
    };

    cpuGovernor = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = "performance";
      description = ''
        CPU frequency governor. A governor that ramps up lazily is an audio-dropout source
        on a slow board, so this is not cosmetic here. Null leaves the kernel's choice alone.
      '';
    };

    statusPort = lib.mkOption {
      type = lib.types.port;
      default = 47811;
      description = ''
        TCP port of the instrument's read-only JSON status socket, which
        `sink tui --remote <host>:<port>` reads. It is fixed in `services.sink`'s
        `ExecStart` (`--status-port 47811`), so changing it here alone would only open the
        wrong hole.
      '';
    };

    utilities = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        The console and ssh tooling that nixpkgs' `profiles/minimal.nix` strips: `less`,
        `curl`, `rsync`, `tmux`, plus the `pi-report` refresher for the boot report. That
        profile sets `environment.defaultPackages = [ ]`, so the box would have no pager for
        `journalctl`/`dmesg`, no downloader and no `rsync` to pull a recording off it. ~15 MB;
        restoring `defaultPackages` instead would drag in perl for no benefit.
      '';
    };

    trimSdCard = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Weekly `fstrim` on the root filesystem. The SD card is the only component on
        these boards that wears out, and discard is cheap when it is batched.
      '';
    };

    immutableUsers = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        `users.mutableUsers = false`: accounts come from the configuration and nothing can
        drift out of it. An appliance is key-only with no passwords to change, and it stops
        a hand-run `usermod`/`passwd` from surviving a deploy. A `mkDefault`.
      '';
    };

    bootReport = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Mount the SD image's FAT firmware partition read-write at boot and write a boot
        report into it. The journal lives on the ext4 root, which macOS cannot read, so this
        is what makes "pull the card and look" a real debugging path for a box that never
        appears on the network - which matters most exactly when the network is what broke.
        SD-image hosts only.
      '';
    };

    fsHealth = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Surface the kernel's per-filesystem ext4 error counter
        (`/sys/fs/ext4/*/errors_count`) on login, on the console, at error level in the
        journal, in the boot report and on the firmware partition.

        The inverse policy did not work: the root filesystem uses ext4's default
        `errors=continue`, so a failing card keeps running on wrong data, and the KERN_ERR
        messages reach a journal nobody reads on a box whose screen is a piano. In November
        2026 that cost three months of unnoticed corruption. `errors=remount-ro` was
        considered and rejected - a Pi that drops to an emergency shell over one bad block
        is a dead instrument, and an unresolvable store path is the better failure. Loud,
        not fatal.
      '';
    };
  };

  config = lib.mkIf cfg.enable (lib.mkMerge [
    {
      # See the header: `console=ttyAMA0` is the Bluetooth UART and mkForce is the only way
      # to remove it from the merged list. `loglevel=4` keeps that port quieter still;
      # journald records kernel messages regardless. `nohibernate`, `root=fstab` and `lsm`
      # are NixOS' own values, re-spelled because mkForce replaces the whole list.
      boot.kernelParams = lib.mkForce (
        [
          "console=ttyS0,115200n8"
          "console=tty0"
        ]
        ++ lib.optional (cfg.wifiCountry != null) "cfg80211.ieee80211_regdom=${cfg.wifiCountry}"
        ++ [
          "nohibernate"
          "root=fstab"
          "loglevel=4"
          "net.ifnames=0"
          "lsm=landlock,yama,bpf"
        ]
      );

      # The instrument's status port. NixOS' firewall is on by default with only ssh open,
      # which is why the remote view timed out (packets dropped) rather than being refused.
      # Read-only by construction: nothing writes back to the instrument.
      networking.firewall.allowedTCPPorts = [ cfg.statusPort ];

      # Container-built deploys arrive as *unsigned* store paths, which the daemon refuses
      # from an untrusted client ("cannot add path ... because it lacks a signature").
      # `root` is in nixpkgs' default already, so only the instrument's user is added.
      nix.settings.trusted-users = [ config.services.sink.user ];
    }

    # Everything a host is likely to own itself is a mkDefault, so a shared host can state
    # its own policy and win instead of colliding with this module.
    {
      services.openssh = {
        enable = lib.mkDefault true;
        settings = {
          PasswordAuthentication = lib.mkDefault false;
          # "no" would break key-based deploys; this allows keys and nothing else.
          PermitRootLogin = lib.mkDefault "prohibit-password";
        };
      };
    }

    (lib.mkIf cfg.utilities {
      environment.systemPackages = with pkgs; [
        less # pager for journalctl, dmesg, and anything piped to it
        curl # is the box on the network at all? can it reach cache.nixos.org?
        rsync # pull the boot report, or a recording, off the box
        tmux # a deploy over wifi can drop an ssh session; this survives it
        (writeShellScriptBin "pi-report" ''
          # Regenerate the boot report now and print it, so it is a debugging tool while the
          # box is up rather than only a record of the last bad boot. `unit` must stay in
          # step with systemd.services.sink-boot-report below.
          unit=sink-boot-report
          [ "''${1:-}" = "--no-refresh" ] || systemctl start "''${unit}.service" >/dev/null 2>&1 || true
          if [ -r /boot/firmware/sink-report.txt ]; then
            cat /boot/firmware/sink-report.txt
          else
            echo "pi-report: no report at /boot/firmware/sink-report.txt (firmware partition not mounted?)" >&2
            exit 1
          fi
        '')
      ];
    })

    (lib.mkIf cfg.trimSdCard {
      services.fstrim.enable = true;
    })

    (lib.mkIf cfg.immutableUsers {
      users.mutableUsers = lib.mkDefault false;
    })

    (lib.mkIf cfg.passwordlessSudo {
      users.users.${config.services.sink.user}.extraGroups = [ "wheel" ];
      security.sudo.wheelNeedsPassword = lib.mkDefault false;
    })

    (lib.mkIf cfg.consoleAutologin {
      services.getty.autologinUser = lib.mkDefault config.services.sink.user;
    })

    (lib.mkIf cfg.zramSwap {
      zramSwap.enable = true;
    })

    (lib.mkIf (cfg.swapFileSize != null) {
      swapDevices = [ { device = "/swapfile"; size = cfg.swapFileSize; } ];
    })

    (lib.mkIf (cfg.garbageCollectDates != null) {
      nix.gc = {
        automatic = true;
        dates = cfg.garbageCollectDates;
        options = "--delete-older-than ${cfg.garbageCollectOlderThan}";
      };
    })

    # Not gated on `bootReport`: keeping a card alive and reading the report off it are
    # separate interests. Appended to nixpkgs' sd-image `options`, which is a list and so
    # merges. (`mkForce` is only needed to *remove* an entry, as `/boot/firmware` shows.)
    (lib.mkIf (config ? sdImage) {
      fileSystems."/".options = [ "noatime" ];
    })

    (lib.mkIf (cfg.cpuGovernor != null) {
      powerManagement.cpuFreqGovernor = cfg.cpuGovernor;
    })

    # The boot report needs the FAT partition mounted, which is the one thing in the
    # reference host that did not work. sd-image.nix defines it with `noauto`, `options` is
    # a list and lists merge, so redefining it with `rw` kept the `noauto` (and /etc/fstab
    # kept it): the partition was never mounted and every report went to the root filesystem
    # instead of the FAT partition macOS can read. mkForce is the only way to remove an
    # entry from a merged list option.
    (lib.mkIf (cfg.bootReport && config ? sdImage) {
      fileSystems."/boot/firmware".options = lib.mkForce [ "rw" "nofail" "umask=0022" ];

      # The earliest possible marker. If the box never reaches multi-user, the late report
      # is never written and "nothing on the card" would be ambiguous: the kernel might never
      # have started, or it might have hung later. `after local-fs.target` is what makes the
      # partition mounted by the time this runs - `before sysinit.target` alone does not,
      # because sysinit.target is ordered after local-fs.target.
      systemd.services.sink-boot-report-early = {
        description = "Record on the firmware partition that the boot got this far";
        wantedBy = [ "sysinit.target" ];
        before = [ "sysinit.target" ];
        after = [ "local-fs.target" ];
        path = [ pkgs.coreutils ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
        };
        script = ''
          dest=/boot/firmware
          [ -d "$dest" ] || exit 0
          echo "sink: reached sysinit at $(date -Is) on kernel $(uname -r)" > "$dest/sink-booted.txt"
          sync
        '';
      };

      systemd.services.sink-boot-report = {
        description = "Write a boot report to the firmware partition";
        wantedBy = [ "multi-user.target" ];
        # Ordered after the things worth reporting on, but not conditional on them
        # succeeding - a failed WiFi association is precisely the interesting case.
        after = [ "sink.service" "wpa_supplicant.service" ];
        path = with pkgs; [
          coreutils
          iproute2
          iw
          util-linux
          procps
        ];
        serviceConfig.Type = "oneshot";
        script = ''
          set -u
          dest=/boot/firmware
          [ -d "$dest" ] || exit 0
          [ -f "$dest/sink-report.txt" ] && cp -f "$dest/sink-report.txt" "$dest/sink-report-previous.txt"
          {
            echo "sink boot report -- $(date -Is)"
            echo
            echo "## system"
            uname -a
            uptime
            echo "temperature (millidegC): $(cat /sys/class/thermal/thermal_zone0/temp 2>/dev/null || echo n/a)"
            echo "cmdline: $(cat /proc/cmdline)"
            echo
            echo "## network"
            ip -brief addr
            ip route
            echo
            echo "## wireless"
            iw dev
            iw dev wlan0 link
            rfkill list
            echo
            echo "## wireless driver"
            dmesg | grep -iE "brcmfmac|brcm|cfg80211|wlan" | tail -40
            echo
            echo "## wpa_supplicant"
            journalctl -b -u wpa_supplicant.service --no-pager -n 40
            echo
            echo "## sink"
            systemctl status sink.service --no-pager -l | head -30
            journalctl -b -u sink.service --no-pager -n 40
            echo
            echo "## fs"
            # The ext4 error counter is what turns "the card is quietly returning bad
            # data" into a line somebody reads; see the fsHealth option.
            if [ -s /run/sink-fs-warning ]; then
              cat /run/sink-fs-warning
            else
              echo "no ext4 errors recorded"
            fi
            echo
            echo "## audio"
            # /proc/asound/pcm carries the same PCM list `aplay -l` prints, without
            # dragging alsa-utils (and through it alsa-plugins, ffmpeg, sdl3 and
            # pipewire) into the build closure of a board that will never use any
            # of them.
            cat /proc/asound/pcm 2>/dev/null || true
            cat /proc/asound/cards
          } > "$dest/sink-report.txt" 2>&1
          # Only this file, not everything the boot has written: a bare `sync` here flushes
          # the ext4 root and the journal too, which is seconds of SD card time on the
          # critical path of multi-user.target for a file nobody reads until something has
          # gone wrong.
          sync -d "$dest/sink-report.txt"
        '';
      };

      # Again a couple of minutes later, so a slow association or a restarting
      # service still ends up in the report.
      systemd.timers.sink-boot-report = {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnBootSec = "2min";
          Unit = "sink-boot-report.service";
        };
      };
    })

    # Loud, not fatal. See the fsHealth option for why this reports rather than
    # mounting with `errors=remount-ro`.
    (lib.mkIf cfg.fsHealth {
      systemd.services.sink-fs-health = {
        description = "Surface the kernel's ext4 error counters";
        wantedBy = [ "multi-user.target" ];
        after = [ "local-fs.target" ];
        path = with pkgs; [
          coreutils
          util-linux
        ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
        };
        script = ''
          set -u
          warn=/run/sink-fs-warning
          rm -f "$warn"
          # One directory per mounted ext4 filesystem. The counters are cumulative for
          # the life of the filesystem, not per boot, which is the point: an error that
          # happened in October still shows up in December.
          for d in /sys/fs/ext4/*; do
            [ -r "$d/errors_count" ] || continue
            count=$(cat "$d/errors_count" 2>/dev/null)
            [ -n "$count" ] || continue
            # `||` rather than a case pattern: two adjacent single quotes end a Nix
            # indented string, so an empty-string case label would terminate it.
            [ "$count" = 0 ] || case $count in *[!0-9]*) continue ;; esac
            dev=$(basename "$d")
            first=$(date -d "@$(cat "$d/first_error_time")" -Is 2>/dev/null || echo unknown)
            last=$(date -d "@$(cat "$d/last_error_time")" -Is 2>/dev/null || echo unknown)
            printf '!! ext4 %s: %s filesystem error(s), first %s, last %s\n' \
              "$dev" "$count" "$first" "$last" >> "$warn"
          done
          if [ ! -s "$warn" ]; then
            echo "no ext4 errors recorded" > "$warn"
            exit 0
          fi
          # >= err, so `journalctl -p err` is enough to notice.
          while IFS= read -r line; do
            echo "sink-fs-health: $line" >&2
          done < "$warn"
          (
            echo "sink: filesystem errors have been recorded on this box"
            cat "$warn"
            echo
            echo "Run 'e2fsck -fn' on the card from another machine before trusting it."
          ) | wall 2>/dev/null || true
          # The FAT partition, when mounted, is what survives a re-flash and what macOS
          # can read -- so record it there too.
          if mountpoint -q /boot/firmware 2>/dev/null; then
            cp -f "$warn" /boot/firmware/sink-fs-warning.txt 2>/dev/null || true
          fi
        '';
      };

      # Login banner. /run is emptied on boot, so this is "errors on the current mount",
      # which is the cumulative counter above.
      environment.etc."profile.d/50-sink-fs-warning.sh".text = ''
        if [ -s /run/sink-fs-warning ] && grep -q '^!!' /run/sink-fs-warning 2>/dev/null; then
          echo "sink: this box's filesystem has recorded errors:" >&2
          cat /run/sink-fs-warning >&2
          echo >&2
        fi
      '';
    })
  ]);
}
