{
  config,
  pkgs,
  lib,
  ...
}:
{
  programs.gamescope = {
    enable = true;
    capSysNice = true;
  };

  programs.steam = {
    enable = true;
    remotePlay.openFirewall = true;
    dedicatedServer.openFirewall = true;
    localNetworkGameTransfers.openFirewall = true;
    gamescopeSession.enable = true;
    extraCompatPackages = with pkgs; [
      proton-ge-bin # Community Proton build with better game compatibility
    ];
    package = pkgs.steam.override {
      # pressure-vessel creates POSIX symlinks in its var/tmp dirs, which fails on
      # NTFS (Steam library on /mnt/hdd). Redirect to /tmp which is on tmpfs.
      extraEnv = {
        PRESSURE_VESSEL_VARIABLE_DIR = "/tmp/pressure-vessel";
      };
    };
  };
  programs.gamemode.enable = true;

  # Wine/Proton sync primitives. Kernel 6.18 exposes CONFIG_NTSYNC=m but nothing
  # loads it, so /dev/ntsync never appears and Proton falls back to esync/fsync.
  # With the module loaded, PROTON_USE_NTSYNC=1 gives native Windows sync and
  # measurably less stutter in D3D12 titles.
  boot.kernelModules = [ "ntsync" ];

  # vkd3d-proton and D3D12 titles map far more VMAs than the 65530 default;
  # hitting the limit shows up as a crash or hang on first level load.
  boot.kernel.sysctl."vm.max_map_count" = 1048576;

  # Wine/Proton tooling that has to exist outside Steam:
  #  - umu-launcher runs a Windows installer (or an AppImage's run path) without
  #    going through Steam, and pins its own Proton build.
  #  - winetricks + cabextract are what a game's setup.sh uses to fetch a native
  #    d3dcompiler_47.dll into the prefix.
  #  - vulkan-tools is the only way to confirm which RADV device the box is
  #    actually using; pciutils answers whether Resizable BAR is live.
  environment.systemPackages = with pkgs; [
    umu-launcher
    winetricks
    cabextract
    vulkan-tools
    pciutils
  ];

  # Workaround for nixpkgs#354513: steam-run libs missing from nix-ld context,
  # causing pressure-vessel architecture detection and wine DLL failures.
  programs.nix-ld.libraries = with pkgs; [
    (pkgs.runCommand "steamrun-lib" { } "mkdir $out; ln -s ${pkgs.steam-run.fhsenv}/usr/lib64 $out/lib")
  ];

  ## Start Steam in gamepad mode when a controller is connected or the home button is pressed
  # udev: auto-start when any game controller is plugged in / connected
  services.udev.extraRules = ''
    ACTION=="add", ENV{ID_INPUT_JOYSTICK}=="1", \
      RUN+="${pkgs.systemd}/bin/systemctl --no-block --machine=edeetee@.host --user start steam-on-demand.service"
  '';

  # triggerhappy: fallback — press the home (mode) button to start Steam
  services.triggerhappy = {
    enable = true;
    user = "root";
    extraConfig = ''
      BTN_MODE 1 systemctl --machine=edeetee@.host --user start steam-on-demand.service
    '';
  };

  systemd.user.services.steam-on-demand = {
    enable = true;
    serviceConfig = {
      Type = "simple";
      ExecStart = "${lib.getExe pkgs.steam} -gamepadui";
      User = "edeetee";
      Environment = ["DISPLAY=:0" "PULSE_LATENCY_MSEC=60"];
    };
  };
}
