# sink-pi: the instrument box.
#
# A Raspberry Pi 3B+ with a MIDI keyboard on USB and the 3.5 mm jack for output; it boots
# into `sink run` and builds nothing.
#
# This is the machine only: hostname, users, wireless, storage and the instrument's own
# settings. What is true because *sink runs on a Pi* comes from the sink repository's
# `nixosModules.piSink` (added in sink-pi/flake.nix), and the machine-wide policy a shared
# Pi has to state once comes from modules/nixos/sink-machine.nix. Which item went where,
# and why this host is its own flake: hosts/sink-pi/README.md.
#
# The sink repository keeps a snapshot of this host for building the image from there; it
# is not the source of truth.
{ config, lib, pkgs, modulesPath, ... }:

let
  local = import ./local.nix;
  authorizedKeys = builtins.filter (k: k != "") (
    lib.splitString "\n" (builtins.readFile ./authorized_keys.txt)
  );
in
{
  imports = [
    (modulesPath + "/profiles/minimal.nix")
    (modulesPath + "/installer/sd-card/sd-image-aarch64.nix")
    ../../modules/nixos/sink-machine.nix
    # The AirPlay receiver in its headless shape (services.airplay.desktop = false
    # below): the same file homeserver-edt imports, inert here without a session.
    ../../modules/nixos/airplay.nix
  ];

  # --- boot ------------------------------------------------------------------
  #
  # The stock mainline aarch64 kernel: Hydra builds it, so it substitutes - unlike
  # nixpkgs' `linux_rpi3`, which has no aarch64 build and costs a full compile for
  # nothing. Its config already has CONFIG_SND_BCM2835=m, CONFIG_BCM2835_VCHIQ=m (the
  # firmware-backed driver behind the jack), CONFIG_MMC_BCM2835=y and CONFIG_BRCMFMAC=m.
  #
  # Both are modules there, so ask for them rather than trusting the device-tree
  # modalias. `brcmfmac` matters: wlan0 appears seconds into boot, and wpa_supplicant
  # starting first stays failed for the whole uptime (nixpkgs#82462).
  boot.kernelModules = [
    "snd_bcm2835"
    "brcmfmac"
    "smsc95xx" # the 3B+'s Ethernet is a USB chip; load it before dhcpcd looks
  ];

  # kernelParams (including the removal of console=ttyAMA0) is owned by
  # modules/nixos/sink-machine.nix: it is a merged list, so one module must own it.

  boot.zfs.forceImportRoot = false; # no ZFS here, and 26.05 warns about the old default

  # No `options snd_bcm2835 enable_hdmi=0`: that parameter is the downstream driver's,
  # and an unknown module parameter stops the mainline module from loading. The jack is
  # asked for by name instead (`audio.device`).

  hardware.enableRedistributableFirmware = true;
  hardware.firmware = [
    pkgs.raspberrypiWirelessFirmware # the wireless chip's blob is not in the kernel
    pkgs.wireless-regdb # channel/power table for the configured country
  ];

  # --- firmware config.txt ---------------------------------------------------
  #
  # The SD image module writes config.txt itself, into a partition already mounted when
  # populateFirmwareCommands runs, so appending from here is denied and adding a line
  # means replacing that whole command. `dtparam=audio=on` is the line the jack might
  # want, but the firmware enables audio by default and `aplay -l` on the device shows
  # `card 0: Headphones [bcm2835 Headphones]` with no such line.

  # Writing an uncompressed image is faster, and the card is the slow part anyway.
  sdImage.compressImage = false;

  # --- identity --------------------------------------------------------------
  networking.hostName = "sink-pi";
  time.timeZone = "Pacific/Auckland";

  # Machine policy from modules/nixos/sink-machine.nix, with this box's country for the
  # kernel's WiFi regulatory domain.
  sinkMachine = {
    enable = true;
    wifiCountry = local.wifi.country;
  };

  # --- users and remote access ----------------------------------------------
  #
  # ssh, sudo and console autologin are machine policy (sink-machine.nix); who may log in
  # is this box's. Both users need the keys: a container-built switch activates over root@
  # or sink@ with sudo.
  users.users.sink.openssh.authorizedKeys.keys = authorizedKeys;
  users.users.root.openssh.authorizedKeys.keys = authorizedKeys;

  # So the box answers to sink-pi.local, instead of needing an address from the router.
  services.avahi = {
    enable = true;
    nssmdns4 = true;
    publish.addresses = true;
    publish.workstation = true;
  };

  # --- wifi ------------------------------------------------------------------
  #
  # wpa_supplicant rather than NetworkManager: one fixed network, no roaming, no
  # interactive use. The radio is 2.4 GHz only. `pskRaw` keeps the passphrase out of the
  # world-readable Nix store; regenerate it with the command in hosts/sink-pi/README.md
  # ("Secrets"), which also covers why this file is committed with placeholders.
  #
  # dhcpcd comes up in the background: nothing here is ordered after
  # network-online.target, the instrument's status socket binds 0.0.0.0 and works without
  # an address, and waiting for the slow WiFi association cost a measured 26.8 s of boot
  # time. The address still arrives.
  networking.dhcpcd.wait = "background";

  networking.wireless = {
    enable = true;
    networks."${local.wifi.ssid}".pskRaw = local.wifi.pskRaw;
    # Explicit, so a second interface cannot confuse it.
    interfaces = [ "wlan0" ];
  };

  # Classic names (`wlan0`, `eth0`) rather than systemd's predictable scheme, so the name
  # the wireless config and the powersave unit use is certain.
  networking.usePredictableInterfaceNames = false;

  # Restart policy and power saving, both keyed on the per-interface unit. With
  # `interfaces = [ "wlan0" ]` nixpkgs defines only `wpa_supplicant-wlan0.service`, no
  # plain `wpa_supplicant.service`: naming the plain one created a stub with no ExecStart
  # (the recurring "Service has no ExecStart= ... Refusing." in the boot reports) while
  # the unit that owns wlan0 got no restart policy. Hence deriving from the list.
  #
  # Power saving has no declarative option and causes latency spikes and dropouts on these
  # boards, so ask the driver, retrying until the interface exists.
  #
  # One `systemd.services` definition for the whole attrset: `<name>` and `= ...` cannot
  # both appear at this level.
  systemd.services =
    lib.listToAttrs (
      map (iface: lib.nameValuePair "wpa_supplicant-${iface}" {
        serviceConfig = {
          Restart = "on-failure";
          RestartSec = 3;
        };
      }) config.networking.wireless.interfaces
    )
    // {
      wifi-powersave-off = {
        description = "Disable WiFi power saving";
        wantedBy = [ "multi-user.target" ];
        after = map (iface: "wpa_supplicant-${iface}.service") config.networking.wireless.interfaces;
        path = [ pkgs.iw ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
        };
        script = ''
          for _ in 1 2 3 4 5; do
            iw dev wlan0 set power_save off && exit 0
            sleep 2
          done
          exit 0
        '';
      };
    };

  # --- the instrument --------------------------------------------------------
  #
  # The machine-wide half (status port, deploy user, governor, memory) is
  # sink-machine.nix. This is what *this* box plays.
  services.sink = {
    enable = true;
    user = "sink";

    # Bluetooth output is off: this box plays through the jack. `pi-sink.nix` guards the
    # Bluetooth stack, BlueALSA, the `bt` PCM, the 460800 overlay, the A2DP patch and the
    # reconnect watcher on this not being null, so null disables the whole path; turning
    # the speaker back on is this line. The address it was measured with:
    # 00:4B:12:F6:26:1E.
    pi.bluetooth.speakerMac = null;

    # Four slow cores, and the fat-lead preset is a five-voice unison supersaw, so this
    # box opens on a light patch, at 44.1 kHz (also the happier rate for the PWM clock)
    # with a large block.
    preset = "chip-tune";
    params = {
      volume = 0.25;
      scale = "pentatonic_minor";
      root = "A";
    };
    audio = {
      # Empty = PortAudio's default output, which on this box is the jack. This is the
      # configuration that played well, so it stays the baseline: naming the card directly
      # (`Headphones`) was the newest change in the build that misbehaves. Revisit once
      # that fault is understood - opening the card makes the kernel's XRUN reports honest.
      device = "";
      samplerate = 44100;
      blocksize = 1024;
      # Write to the card with libasound directly: PortAudio's ALSA backend times itself
      # from a playback position this driver refreshes every 10 ms, which is the popping
      # (64 stream restarts in 40 s; a direct blocking client ran 15 s at two period sizes
      # with 0 errors). `hw:0,0` also skips the `default` plugin PCM. Empty keeps PortAudio;
      # see plans/remove-popping.md.
      alsa_device = "hw:0,0";
      # How much audio to queue on the card, in microseconds - most of the output latency,
      # since the blocking writer is woken at period boundaries and fills the queue.
      # Measured 2026-10-03 (plans/latency.md): by direct probe, 0 errors at 50000 and
      # 40000, 27 underruns at 20000; through the engine (six-note chord, 1024-frame
      # blocks, pinned, nice -19) 1 underrun at 50000 and 40000, 120 in 30 s at 25000; mean
      # queued audio 35.0 ms at 50000 against 28.2 ms at 40000. So 40000 is the lowest
      # that behaves, for ~7 ms less delay. It cannot go lower while a block occasionally
      # overruns the 23.2 ms budget by 30-100 ms: the supply is next to look at
      # (/sys/class/hwmon/hwmon1/in0_lcrit_alarm reads 1 here).
      alsa_latency_us = 40000;
    };
    midi.device = "MPK mini";
  };

  # --- airplay ----------------------------------------------------------------
  #
  # A headless receiver: no session here, so shairport-sync writes ALSA straight to the
  # card the instrument is on. That is not a fight for the device - the bcm2835 driver
  # exposes eight playback substreams, and a second client is drained in real time without
  # disturbing the synth's stream (measured; hosts/sink-pi/AIRPLAY.md). An idle receiver
  # holds no device at all, so the two share the card only during playback.
  #
  # AirPlay 2 (the default) brings nqptp and the ephemeral-UDP firewall range the module
  # opens; this box can afford the ffmpeg-sized part of that closure.
  services.airplay = {
    enable = true;
    desktop = false;

    # The same card the instrument opens, named directly for the same reason as the
    # synth's alsa_device: the plugin layer's own conversion was the popping.
    outputDevice = "hw:0,0";
  };

  # --- small and headless ----------------------------------------------------
  #
  # The boot report, the firmware partition and the trusted deploy user are in
  # modules/nixos/sink-machine.nix; what is left here is this box's housekeeping.

  # No documentation build: a large part of a NixOS closure, and nothing here reads it.
  documentation.enable = false;

  services.journald.extraConfig = ''
    SystemMaxUse=128M
    Storage=persistent
  '';

  boot.tmp.cleanOnBoot = true;

  environment.systemPackages = with pkgs; [
    # Deliberately not alsa-utils: `speaker-test` drains the PCM and `aplay -L` lists
    # nothing for BlueALSA even when it plays, and it drags alsa-plugins -> ffmpeg -> sdl3
    # -> pipewire into a headless board's closure. `sink-tone` and `sink devices` replace
    # them on the same PortAudio stack as the synth.
    iw # iw dev / iw dev wlan0 link: is the radio associated at all?
    usbutils # lsusb: is the keyboard actually there?
    kmod # lsmod / modinfo snd_bcm2835
    procps # top/ps
    # The same binary the service runs, so `sink render`, `sink analyse` and an
    # interactive `sink run` are available by name over ssh and at the console.
    config.services.sink.package
    # bluez and bluez-alsa existed only for the Bluetooth speaker; re-add them in the
    # commit that re-enables it.
  ];

  system.stateVersion = "26.05";
}
