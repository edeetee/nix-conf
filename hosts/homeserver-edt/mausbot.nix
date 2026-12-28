# MausBot (OpenMausBot) — self-hosted AI bot server with a phone app.
#
# Imperative upstream install with a thin Nix shim, like pengvin.nix/pi.nix:
# upstream ships fast and the phone/desktop apps expect a server younger than
# 90 days, so nothing is pinned in Nix. Nix owns what must survive a rebuild:
#   * the npm install into ~/.local/share/mausbot (mausbot-install oneshot);
#   * the systemd service with the thin profile (browser off, no VM unless a
#     bot asks, no sandbox, cgroup caps so a game always wins the box);
#   * first-run config.json (only written if absent — the app owns it after);
#   * the tailnet way-in (`--tailscale`, port 8799, phone pairs by code);
#   * `mausbot-pair` / `mausbot-update` helpers.
#
# Design, measurements, partner/multi-user notes and follow-ups: MAUSBOT.md.
{ config, pkgs, lib, ... }:

let
  stateDir = "/mnt/hdd/mausbot"; # root is 92% full; bots' work lives on the HDD
  installDir = "/home/edeetee/.local/share/mausbot";
  port = 8799;
  node = pkgs.nodejs_24;

  # Written only on first start. The app rewrites config.json on every change,
  # so this is a seed, not a managed file.
  firstConfig = pkgs.writeText "mausbot-config.json" (builtins.toJSON {
    # Phone-only, thin profile: no browser, no desktop/computer setup.
    features.browser = false; # no Chromium per bot (~400 MB saved each)
    features.sharedComputers = false; # never lend a computer to this server
    localVm = {
      mode = "shared";
      maxInstances = 1; # minimum allowed; none start unless a bot asks
      memoryGb = 2;
      cpus = 1;
      idleTimeoutMinutes = 5;
    };
    threads.maxConcurrentPerBot = 1; # default is 1 per 2 GB, min 3
    # primary MausBot overrides this per bot with maxThreads=16 (PATCH /api/bots/<id>)
    # while every other/new bot stays at 1. Allow up to 500 tool calls per
    # turn (upstream default is 200): cost is bounded by the budget proxy, not a
    # low tool-call cap.
    maxTurnToolCalls = 500;
    # explicit engine list (a non-empty "instances" replaces the built-in fleet)
    instances = {
      pi = { driver = "piAgent"; };
      openaiCompat = { driver = "openai-compat"; };
      goose = {
        driver = "customAcp";
        displayName = "Goose";
        config.cli = "/run/current-system/sw/bin/goose-acp";
        config.versionCommand = "/run/current-system/sw/bin/goose --version";
      };
    };
    threads.eventLogRetentionDays = 30; # closed conversation logs: 30 d, not forever
    burst.maxParallel = 1; # default 10 could start ten engines at once
    # harness/extensions/* mapped onto MausBot (see harness/README.md):
    everyBotRules = ''
      Keep shell command output small: use head/tail or summaries, or write long
      output to a file and read selected lines. Do not paste large outputs back.
      Be conservative with memory and CPU. Every bot shares one 2 GB cgroup with
      this server and all other bots, so one heavy child process stalls the whole
      app for everyone. Do NOT run builds or installs: no nix build, nixos-rebuild,
      nixos-deploy, nix flake check, npm/pip/cargo install, no compilers (rustc,
      cargo, gcc), no bundling, no big test suites, no archive unpacking, no
      Chromium. Use the config that is already deployed and read files, grep and
      small scripts instead; if something genuinely has to be built, stop and ask
      the human. Run at most one non-trivial command at a time, keep commands
      short (wrap them in timeout) and never leave a command running in the
      background.
    '';
    context = {
      autoCompact = true;
      compactAt = 0.5; # earlier than the 0.8 default (idle-compact intent)
    };
  });

  # Shared environment for the server and the CLI helpers.
  env = ''
    export HOME=/home/edeetee
    export PATH="${node}/bin:${pkgs.bash}/bin:$PATH"
    export OMB_DATA_DIR="${stateDir}"
    export OMB_PORT="${toString port}"
    export OMB_BOT_BOX=0
    # No MausBot-server communication (see docs/security/analytics).
    export OMB_OFF_THE_GRID=1
    export OMB_TELEMETRY=0
    export DO_NOT_TRACK=1
    export OMB_DAILY_CHECKIN=0
    export OMB_DISABLE_ANNOUNCEMENTS=1
    export OMB_UPGRADE_PROMPTS=off
    export OMB_PHONE_PUSH=0
    export OMB_PHONE_RELAY=0
    export OMB_LICENSE_REFRESH=off
    # Local-only sign-in codes: Mailpit catches them on 127.0.0.1:1025; no mail
    # leaves the box. Read them with `mausbot-codes`.
    export OMB_SIGNIN_SMTP_URL="smtp://127.0.0.1:1025"
    export OMB_SIGNIN_SMTP_FROM="mausbot@homeserver-edt.local"
    export OMB_SIGNIN_EMAILS="edeetee@homeserver-edt.local"
    export OMB_SIGNIN_MEMBER_EMAILS="greta@homeserver-edt.local"
    # Last-resort hard block: point the control plane at a dead local port so
    # any call that ignores Off-the-grid fails instantly on-box instead of
    # reaching MausBot's account service. (Drop this line if startup rejects it.)
    export OMB_CONTROL_PLANE_URL="http://127.0.0.1:9"
    export OMB_DEEPSEEK_API_KEY="$(cat ${config.sops.secrets.deepseek-api-key.path})"
    # budget-aware engine: openai-compatible instance via the local budget proxy
    export OMB_OPENAI_COMPAT_API_KEY="$(cat ${config.sops.secrets.deepseek-api-key.path})"
    export OPENAI_COMPAT_API_KEY="$OMB_OPENAI_COMPAT_API_KEY"
    export OPENAI_COMPAT_URL="http://127.0.0.1:8798"
    export OPENAI_COMPAT_MODEL="deepseek-chat"
    # Per-bot cap, enforce mode: a bot using more than this per running engine
    # gets its largest engine stopped by the app's own watchdog (SIGTERM, then
    # SIGKILL) after 30 s over the cap, or immediately while the host is short
    # of memory. Without a number here the app only logs ("watch only").
    export OMB_BOT_MEMORY_MAX_MB="1024"
    # Inherited by spawned pi engines too: 192M throttled/OOM'd pi sessions
    # (pi keeps the whole session tree in RAM). 768M lets a turn fit; the
    # per-bot watchdog and MemoryMax=3G remain the real bounds.
    export NODE_OPTIONS="--max-old-space-size=768 --max-semi-space-size=4"
  '';

  startScript = pkgs.writeShellScript "mausbot-start" ''
    set -euo pipefail
    ${env}
    cd "${installDir}"
    exec "${installDir}/node_modules/.bin/openmausbot" serve \
      --tailscale --no-open \
      --data-dir "${stateDir}" --port "${toString port}"
  '';

  # Refuse to start while a game is running, like localLlm's guard. Steam is a
  # *user* unit, hence the --machine query.
  steamGuard = pkgs.writeShellScript "mausbot-steam-guard" ''
    if ${pkgs.procps}/bin/pgrep -u edeetee -f 'steam.*-gamepadui' >/dev/null 2>&1; then
      echo "mausbot: a Steam session is active, not starting (start it after the game)" >&2
      exit 1
    fi
  '';

  seedConfig = pkgs.writeShellScript "mausbot-seed-config" ''
    set -eu
    mkdir -p "${stateDir}"
    if [ ! -e "${stateDir}/config.json" ]; then
      cp ${firstConfig} "${stateDir}/config.json"
      chmod 0600 "${stateDir}/config.json"
    fi
  '';
in
{
  systemd.tmpfiles.rules = [
    "d ${stateDir} 0750 edeetee users -"
    "d ${stateDir}/mail 0750 edeetee users -"
    "d ${installDir} 0750 edeetee users -"
  ];

  # Install from npm once (or after a wipe); updates are explicit:
  # `sudo -u edeetee mausbot-update && systemctl restart mausbot`.
  systemd.services.mausbot-install = {
    description = "Install MausBot (openmausbot) from npm";
    wantedBy = [ "multi-user.target" ];
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    path = [ node pkgs.bash ];
    serviceConfig = {
      Type = "oneshot";
      User = "edeetee";
      Group = "users";
      Environment = [
        "HOME=/home/edeetee"
        "npm_config_ignore_scripts=true"
        "npm_config_update_notifier=false"
      ];
      ExecCondition = "${pkgs.bash}/bin/bash -c \"! test -x ${installDir}/node_modules/.bin/openmausbot\"";
      ExecStart = "${node}/bin/npm install --prefix ${installDir} openmausbot@latest";
      RemainAfterExit = true;
    };
  };

  # Local SMTP sink so sign-in codes for People invites (e.g. Greta) never
  # touch an external mail service. Web UI on 127.0.0.1:8025 only; read codes
  # from the phone with `mausbot-codes`.
  systemd.services.mailpit = {
    description = "Mailpit local SMTP catcher for MausBot sign-in codes";
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      Type = "simple";
      User = "edeetee";
      Group = "users";
      ExecStart = ''${pkgs.mailpit}/bin/mailpit --smtp 127.0.0.1:1025 --listen 127.0.0.1:8025 --database ${stateDir}/mail/mailpit.db'';
      Restart = "on-failure";
      RestartSec = 5;
      MemoryMax = "128M";
      CPUWeight = 20;
      Nice = 10;
    };
  };

  systemd.services.mausbot = {
    description = "MausBot (OpenMausBot) self-hosted AI bot server";
    wantedBy = [ "multi-user.target" ];
    after = [
      "network-online.target"
      "tailscaled.service"
      "mausbot-install.service"
      "mailpit.service"
      "budget-proxy.service"
    ];
    wants = [
      "network-online.target"
      "mailpit.service"
      "budget-proxy.service"
    ];
    preStart = "${seedConfig}";
    serviceConfig = {
      Type = "simple";
      User = "edeetee";
      Group = "users";
      WorkingDirectory = installDir;
      ExecStartPre = "${steamGuard}";
      ExecStart = "${startScript}";
      # Hand the unit's cgroup subtree to the server process so OpenMausBot can
      # use its own cap ladder (per-engine sub-cgroups) instead of only watching.
      Delegate = true;
      # Belt-and-braces: only loopback + the DeepSeek API need egress; no
      # MausBot domains are allowlisted.
      Restart = "on-failure";
      RestartSec = 10;

      # Idle server ~240 MB, a turn peaks ~1.2 GB. Deliberately NO MemoryHigh:
      # that is what throttled the whole service (kernel parks the Node main
      # thread in __mem_cgroup_handle_over_high for 10-50 s and the app freezes
      # for everyone) when one child went big. MemoryMax is only an OOM
      # backstop, generous enough for a real turn; the per-bot watchdog
      # (OMB_BOT_MEMORY_MAX_MB above) is what stops the offender.
      MemoryMax = "3G";
      MemorySwapMax = "0";
      CPUWeight = 20;
      IOWeight = 20;
      Nice = 5;
    };
  };

  environment.systemPackages = [
    (pkgs.writeShellScriptBin "mausbot-pair" ''
      set -euo pipefail
      ${env}
      exec "${installDir}/node_modules/.bin/openmausbot" pair "$@"
    '')
    (pkgs.writeShellScriptBin "mausbot-codes" ''
      set -euo pipefail
      ids="$(${pkgs.curl}/bin/curl -s 'http://127.0.0.1:8025/api/v1/messages?limit=5' \
        | ${pkgs.jq}/bin/jq -r '.messages[].ID')"
      for id in $ids; do
        ${pkgs.curl}/bin/curl -s "http://127.0.0.1:8025/api/v1/message/$id" \
          | ${pkgs.jq}/bin/jq -r '"--- \(.Subject)\n\(.Text)"'
      done
    '')
    (pkgs.writeShellScriptBin "mausbot-update" ''
      set -euo pipefail
      export HOME=/home/edeetee
      export npm_config_ignore_scripts=true
      ${node}/bin/npm install --prefix "${installDir}" openmausbot@latest
    '')
  ];
}
