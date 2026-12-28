# Desktop / display / audio / bluetooth for homeserver-edt
{ pkgs, ... }:
{
  services.displayManager = {
    autoLogin = {
      enable = true;
      user = "edeetee";
    };
    sddm.enable = true;
  };

  services.desktopManager.plasma6.enable = true;

  # ── Never suspend ──────────────────────────────────────────────────────
  # This machine runs server services (Cockpit, transmission, ...)
  # and must stay up. Suspending (KDE Plasma's default idle-suspend) drops the
  # WiFi and, on resume, triggers Avahi to re-probe its hostname and spuriously
  # rename homeserver-edt.local -> homeserver-edt-2.local, breaking mDNS.
  # Block suspend/hibernate at the logind level so no trigger can sleep it.
  services.logind.settings.Login = {
    IdleAction = "ignore";
    HandleLidSwitch = "ignore";
    HandleLidSwitchExternalPower = "ignore";
  };

  systemd.sleep.settings.Sleep = {
    AllowSuspend = "no";
    AllowHibernation = "no";
    AllowSuspendThenHibernate = "no";
    AllowHybridSleep = "no";
  };

  # Bluetooth — needed for DualShock controllers
  hardware.bluetooth = {
    enable = true;
    powerOnBoot = true;
  };

  # Force Bluetooth adapter power on after KDE login (KDE/Bluedevil can save a
  # powered-off state at shutdown).
  systemd.user.services.bt-power-on = {
    description = "Force Bluetooth power on after KDE login";
    after = [ "plasma-plasmashell.service" ];
    wantedBy = [ "plasma-plasmashell.service" ];
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${pkgs.bluez}/bin/btmgmt power on";
      RemainAfterExit = true;
    };
  };

  # Enable wake for all Bluetooth USB controllers
  services.udev.extraRules = ''
    ACTION=="add", SUBSYSTEM=="usb", ATTR{bDeviceClass}=="e0", TEST=="power/wakeup", ATTR{power/wakeup}="enabled"
  '';

  security.rtkit.enable = true;

  # ── Audio: PipeWire with low-latency tuning ─────────────────────────

  services.pipewire = {
    enable = true;
    audio.enable = true;
    pulse.enable = true;
    # Bluetooth headset mic quality: use mSBC (wideband 16kHz) instead of
    # CVSD (narrowband 8kHz) for the HFP profile. Without this, opening the
    # mic (voice chat, sox monitor) flips the headset A2DP->HFP and audio
    # drops to phone quality — noticeably worse than macOS (which uses mSBC).
    wireplumber.extraConfig."92-bt-msbc" = {
      "monitor.bluez.properties" = {
        "bluez5.enable-msbc" = true;
      };
    };
    # AMD HDMI audio quirk: an idle sink is left in ALSA "RUNNING" state
    # with no data feeding it (appl_ptr frozen, hw_ptr advancing), which the
    # GPU renders as a constant full-volume sputter while VLC is paused.
    # `node.pause-on-idle` pauses the node (stops the DMA) the moment the
    # stream goes idle, instead of the default "keep processing" behaviour.
    # Suspend stays disabled so the device is never closed/re-opened (that
    # causes a pop on resume).
    wireplumber.extraConfig."92-no-idle-noise" = {
      "monitor.alsa.rules" = [
        {
          matches = [
            { "node.name" = "~alsa_output.*"; }
          ];
          actions = {
            update-props = {
              "node.pause-on-idle" = true;
              "session.suspend-timeout-seconds" = 0;
            };
          };
        }
      ];
    };
    extraConfig.pipewire = {
      "92-low-latency" = {
        "context.properties" = {
          "default.clock.quantum" = 1024;
          "default.clock.min-quantum" = 32;
          "default.clock.max-quantum" = 1024;
        };
      };
    };
    extraConfig.pipewire-pulse = {
      "92-low-latency" = {
        "pulse.properties" = {
          # 256/48000 (~5.3ms) is the PipeWire default. 128/48000 was too
          # aggressive for consumer apps (VLC) and caused underrun/crackle.
          "pulse.min.req" = "256/48000";
          "pulse.min.quantum" = "256/48000";
        };
      };
    };
  };

  # Tell Wine/Steam's PulseAudio driver to use lower latency
  # Default is ~200ms. 60ms is the Proton community standard — any lower
  # and winepulse.drv can't refill buffers reliably, causing pops.
  # See: https://github.com/ValveSoftware/Proton/issues/1209
  environment.variables.PULSE_LATENCY_MSEC = "60";

  # ── AirPlay receiver ───────────────────────────────────────────────────
  # iPhone → "homeserver-edt" in the AirPlay output list → audio comes out of
  # the default PipeWire sink (HDMI → TV). Runs as a user service inside the
  # session above, because the per-user PipeWire socket is only reachable from
  # there. Details and troubleshooting: AUDIO.md / AIRPLAY.md.
  services.airplay.enable = true;

  # ── Unattended power-off ───────────────────────────────────────────────
  # Long jobs here (a repack extraction runs an hour or more) run in a transient
  # *user unit*, not a login session, so polkit's "active session" allowance for
  # power-off does not apply to them, and the NOPASSWD sudo rules grant
  # `systemctl reboot` rather than poweroff. Grant this one user the two shutdown
  # actions instead of widening sudo: shutdown is an availability action, not
  # privilege escalation, and it lets a job that finishes at night leave the box
  # powered down rather than idling at ~50 W until someone notices.
  #
  # Deliberately excludes suspend/hibernate: this host must never sleep (see the
  # logind block above), and those actions are separate polkit ids anyway.
  # Also let this user manage systemd units without a password, so an agent
  # (or a shell script) can `systemctl restart <svc>` / `start` / `stop` /
  # `daemon-reload` with no sudo at all — systemctl goes over the private bus
  # and asks polkit, so these three action ids cover the whole unit lifecycle.
  # Deliberately NOT org.freedesktop.policykit.exec (that would be
  # passwordless root) and none of the login1/reboot ids: the sudoers rules in
  # modules/nixos/reboot-to-windows.nix still own reboots.
  security.polkit.extraConfig = ''
    polkit.addRule(function(action, subject) {
      if (subject.user == "edeetee" &&
          (action.id == "org.freedesktop.login1.power-off" ||
           action.id == "org.freedesktop.login1.power-off-multiple-sessions" ||
           action.id == "org.freedesktop.systemd1.manage-units" ||
           action.id == "org.freedesktop.systemd1.manage-unit-files" ||
           action.id == "org.freedesktop.systemd1.reload-daemon")) {
        return polkit.Result.YES;
      }
    });
  '';
}
