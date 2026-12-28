# Active again (2026-12-28): switched on automatically by
# `gaming-mode-steam-watch` while a Steam session is running, and cleared when
# it stops. `gaming on|off|status|run -- <cmd>` still works by hand.
#
# Gaming mode: take down the background consumers that fight a game for RAM and
# VRAM and have **no UI to complain through**.
#
# Deliberately NOT touched: `kodi-tv`, `airplay-nowplaying`, `shairport-sync`,
# `uxplay`. Those are visible and owner-driven — if Kodi is playing a film, that
# is a decision, not a background job stealing the card, and stopping them would
# turn "I am watching something" into a mystery. The only silent consumer here is
# `localLlm`: a 21 GB MoE holding ~9.8 GiB of VRAM and peaking at **13.2 GiB of
# RAM** (measured, `systemctl status localLlm`) on a 15.9 GiB box. That is the
# one thing that can turn a game into a stutter or an OOM kill with nothing on
# screen to explain it.
#
# Shape: a **target**, not a script. `Conflicts=` is symmetric in effect, so
# whichever side starts first wins: `gaming on` stops the victims, and anything
# that tries to start a victim (a boot-time `wantedBy`, a client, a systemd
# restart) stops the mode instead. That is what makes it enforceable rather than
# advisory. It does *not* buy preemption — the card has none worth relying on
# (`plans/local-qwen.md` §6) — so the ordering only ever helps when the mode
# comes first.
#
# Cross-manager limit worth knowing: the game and session units
# (`steam-on-demand`, `kodi-tv`) live in edeetee's *user* manager, and systemd
# cannot express a conflict across managers. So this target holds system units
# only: a system-side watcher (`gaming-mode-steam-watch`, below) polls the user
# manager and flips the mode while a Steam session runs; `gaming on|off` stays
# available by hand (or from the phone, via kde-connect-run-commands.nix).
{
  config,
  lib,
  pkgs,
  ...
}:

let
  # System units the mode takes down. Add here, not in the callers. Given as
  # `systemd.services` attribute names (no `.service`): `localLlm.service` as a key
  # would define a *second* attribute that resolves to the same unit name as
  # llama-cpp.nix's `localLlm`, and the two would silently race for the unit.
  victims = [ "localLlm" "mausbot" ];
  victimUnits = map (u: "${u}.service") victims;

  mode = "gaming-mode.target";
  expireTimer = "gaming-mode-expire.timer";
  llm = "localLlm.service";
  gaming = pkgs.writeShellScriptBin "gaming" ''
    set -euo pipefail

    mode=${mode}
    victims=${lib.escapeShellArgs victimUnits}

    usage() {
      echo "usage: gaming [on|off|status|run -- <command> [args...]]" >&2
      exit 2
    }

    case "''${1:-status}" in
      on)
        systemctl start "$mode"
        systemctl restart ${expireTimer}
        echo "gaming: on — stopped: $victims"
        echo "gaming: clears itself in 3 h, or now with: gaming off"
        ;;
      off)
        systemctl stop ${expireTimer} || true
        systemctl stop "$mode" || true
        echo "gaming: off — the endpoint is back on demand: it starts on the next request"
        ;;
      status)
        if systemctl is-active --quiet "$mode"; then echo "mode: on"; else echo "mode: off"; fi
        # shellcheck disable=SC2086
        systemctl is-active $victims || true
        ;;
      run)
        shift
        [ "''${1:-}" = "--" ] && shift
        [ "$#" -gt 0 ] || usage
        systemctl start "$mode"
        systemctl restart ${expireTimer}
        rc=0
        "$@" || rc=$?
        systemctl stop ${expireTimer} || true
        systemctl stop "$mode" || true
        exit "$rc"
        ;;
      *) usage ;;
    esac
  '';

  # Steam lives in edeetee's user manager and systemd cannot express a conflict
  # across managers, so poll the user unit: the mode is on while Steam runs and
  # off when it stops. It only clears the mode it started itself, so a manual
  # `gaming on` is left alone.
  steamWatch = pkgs.writeShellScript "gaming-mode-steam-watch" ''
    set -u
    systemctl=${config.systemd.package}/bin/systemctl
    steam=false
    started=0
    while true; do
      if $systemctl --machine=edeetee@.host --user is-active --quiet steam-on-demand.service; then
        if [ "$steam" != true ]; then
          $systemctl start ${mode} || true
          $systemctl restart ${expireTimer} || true
          started=1
          echo "gaming: steam is running — gaming mode on (stopping: ${lib.concatStringsSep " " victimUnits})"
        fi
        steam=true
      elif [ "$steam" = true ]; then
        if [ "$started" = 1 ] && $systemctl is-active --quiet ${mode}; then
          $systemctl stop ${expireTimer} || true
          $systemctl stop ${mode} || true
          echo "gaming: steam stopped — gaming mode off"
        fi
        steam=false
        started=0
      fi
      sleep 3
    done
  '';
in
{
  environment.systemPackages = [ gaming ];

  systemd.targets.gaming-mode = {
    description = "Gaming mode: silent background RAM/VRAM consumers are stopped";
  };

  # Forgetting to switch the mode off would silence the LLM endpoint
  # indefinitely, and the first symptom is a *connection error* from the Mac, not
  # "gaming mode is on". So the mode expires by itself. It clears the mode only
  # and never starts localLlm: a timer that started the model is exactly the
  # start-during-a-game case this module exists to prevent. `localLlm`'s own
  # ExecStartPre gate covers the "someone asks for it mid-game" case instead.
  systemd.services =
    lib.genAttrs victims (_: {
      conflicts = [ mode ];
    })
    // {
      gaming-mode-expire = {
        description = "Clear gaming mode after a long play session";
        script = ''
          ${config.systemd.package}/bin/systemctl stop ${expireTimer} || true
          ${config.systemd.package}/bin/systemctl stop ${mode} || true
        '';
        serviceConfig = {
          Type = "oneshot";
        };
      };

      gaming-mode-steam-watch = {
        description = "Turn gaming mode on while a Steam session is running";
        wantedBy = [ "multi-user.target" ];
        serviceConfig = {
          Type = "simple";
          ExecStart = steamWatch;
          Restart = "always";
          RestartSec = 5;
        };
      };
    };

  systemd.timers.gaming-mode-expire = {
    description = "Expire gaming mode after 3 h";
    timerConfig = {
      # Relative to the timer's own activation, i.e. to `gaming on`.
      OnActiveSec = "3h";
      Unit = "gaming-mode-expire.service";
    };
  };

  # Let the desktop user flip the mode without a password. Scoped to these unit
  # names on purpose: this is not a general manage-units grant, and it is why
  # `gaming on` works from a game launch option or the phone but not from an
  # unattended login (no *active local* session, so no rule match).
  security.polkit.extraConfig = ''
    // Gaming mode (modules/nixos/gaming-mode.nix).
    polkit.addRule(function(action, subject) {
      if (action.id != "org.freedesktop.systemd1.manage-units") return;
      var unit = action.lookup("unit");
      var allowed = ["gaming-mode.target", "gaming-mode-expire.timer", "localLlm.service"];
      if (allowed.indexOf(unit) === -1) return;
      if (subject.user === "edeetee" && subject.local && subject.active) {
        return polkit.Result.YES;
      }
    });
  '';
}
