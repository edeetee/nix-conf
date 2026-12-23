# Boot configuration for homeserver-edt
{ config, pkgs, ... }:
{
  time.timeZone = "Pacific/Auckland";
  boot = {
    consoleLogLevel = 0;
    initrd.verbose = false;
    plymouth.enable = true;
    kernelParams = [
      "quiet"
      "splash"
      "loglevel=3"
      "vga=current"
      "rd.systemd.show_status=false"
      "rd.udev.log_level=3"
      "udev.log_priority=3"
      "snd_hda_intel.power_save=0"
      "snd_hda_intel.power_save_controller=N"
      # TONIC USB SSD (JMicron 152d:0581 bridge, /dev/sdb, the GTA VI drive) stalls
      # under the game's sustained random reads: 8+ UAS commands hang 30-45 s,
      # then uas_eh_device_reset_handler resets the device and the reads fail
      # ('I/O error, dev sdb'). Three such resets in five minutes on 2026-12-23
      # froze the title each time until the reset succeeded. 'u' = ignore UAS:
      # force usb-storage BOT mode, the standard fix for JMS58x bridges.
      "usb-storage.quirks=152d:0581:u"
    ];

    loader = {
      systemd-boot.enable = true;
      efi.canTouchEfiVariables = true;
      systemd-boot.configurationLimit = 5;
      timeout = 1;
    };

    supportedFilesystems = [ "ntfs" ];
    binfmt.emulatedSystems = [ "aarch64-linux" ];
  };
}
