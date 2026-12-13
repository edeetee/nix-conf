# Local LLM endpoint: llama.cpp's `llama-server` as a system service.
#
# Design, measurements and the decisions behind these defaults live in
# plans/local-qwen.md. Short version: the GPU is the TV's GPU, RAM is tighter
# than VRAM, and the model is a 4-bit MoE whose experts are split between VRAM
# and DRAM.
#
# NixOS-only module: it uses systemd, tmpfiles and users. Never import it from
# modules/common.nix, which the Darwin configurations also consume.
{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.localLlm;

  # Both variants are in nixpkgs; neither needs an .override.
  package =
    {
      vulkan = pkgs.llama-cpp-vulkan;
      rocm = pkgs.llama-cpp-rocm;
    }
    .${cfg.backend};

  # Outside a login session there is no VK_ICD_FILENAMES in the environment, so
  # the Vulkan loader finds no driver and llama-server dies at start.
  backendEnv =
    {
      vulkan = {
        VK_ICD_FILENAMES = "${pkgs.mesa}/share/vulkan/icd.d/radeon_icd.${pkgs.stdenv.hostPlatform.parsed.cpu.name}.json";
        LD_LIBRARY_PATH = "/run/opengl-driver/lib";
        # This host sets nixpkgs.config.rocmSupport, which puts HIP into the
        # Vulkan package too; llama.cpp then picks ROCm0 and skips the Vulkan
        # device as a duplicate id. gfx1031 is not a supported ROCm target, so
        # the override is needed whichever "backend" was chosen.
        HSA_OVERRIDE_GFX_VERSION = "10.3.0";
      };
      rocm = {
        # gfx1031 (RX 6700 XT) is not a supported ROCm target: it only runs by
        # masquerading as gfx1030. Measure before choosing this backend — see the
        # ROCm/Vulkan split in plans/local-qwen.md §2 D2.
        HSA_OVERRIDE_GFX_VERSION = "10.3.0";
        LD_LIBRARY_PATH = "/run/opengl-driver/lib";
      };
    }
    .${cfg.backend};

  # With socket activation the server moves to a private loopback port: systemd
  # keeps the public socket bound, so anything else binding the same address
  # would fail with EADDRINUSE. The proxy is what the LAN talks to.
  effectiveHost = if cfg.socketActivation then "127.0.0.1" else cfg.host;
  effectivePort = if cfg.socketActivation then cfg.backendPort else cfg.port;

  # `--fit` (llama.cpp's automatic layer/tensor/context fitting) is ON by
  # default in this version, so it is deliberately not passed here: the
  # remaining knobs below are the ones worth pinning.
  args = [
    "--model"
    cfg.model
    "--host"
    effectiveHost
    "--port"
    (toString effectivePort)
    "--ctx-size"
    (toString cfg.contextSize)
    "--parallel"
    (toString cfg.parallel)
    "--cache-type-k"
    cfg.kvQuant
    "--cache-type-v"
    cfg.kvQuant
    "--flash-attn"
    "on"
    # Without --jinja the chat template is not applied and tool calls do not
    # work, which is the whole point of this endpoint.
    "--jinja"
  ]
  ++ lib.optionals (cfg.mmproj != null) [
    "--mmproj"
    cfg.mmproj
  ]
  ++ lib.optionals (cfg.sleepIdleSeconds != null) [
    "--sleep-idle-seconds"
    (toString cfg.sleepIdleSeconds)
  ]
  ++ lib.optionals (cfg.modelAlias != null) [
    "--alias"
    cfg.modelAlias
  ]
  # --fit (on by default) aborts instead of adapting when --n-cpu-moe has set
  # tensor buft overrides and its 1 GiB VRAM margin cannot be met:
  #   common_fit_params: failed to fit params to free device memory:
  #   model_params::tensor_buft_overrides already set by user, abort
  # So the split below is the plan, and the fitter stays out of it.
  ++ lib.optionals (cfg.cpuMoeLayers != null) [
    "--fit"
    "off"
  ]
  ++ lib.optionals (cfg.cpuMoeLayers != null) [
    "--n-cpu-moe"
    (toString cfg.cpuMoeLayers)
  ]
  ++ cfg.extraArgs;

  # Fails the start rather than fighting for the GPU with something the user is
  # watching. Cheap and honest: the card has no useful preemption.
  guard = pkgs.writeShellScript "localLlm-guard" ''
    set -u

    if [ -e "${cfg.stateDir}/paused" ]; then
      echo "localLlm: paused (rm ${cfg.stateDir}/paused to allow starts)"
      exit 1
    fi
    ${lib.optionalString cfg.guardAgainstSteam ''
      # `gaming-mode.target` (modules/nixos/gaming-mode.nix) is a system unit, so
      # a plain query is the right one here: it is what makes a manual
      # `systemctl start localLlm` refuse to steal the card back mid-game.
      if ${config.systemd.package}/bin/systemctl is-active --quiet gaming-mode.target; then
        echo "localLlm: gaming mode is active, not taking the GPU"
        exit 1
      fi
      # Ask edeetee's *user* manager for Steam: `steam-on-demand` is a user unit
      # (modules/nixos/steam.nix), so the unqualified query this used to do ran
      # against the system manager, found no such unit and always answered
      # "inactive" — the gate never fired. Verified: the unit exists only in the
      # user manager.
      if ${config.systemd.package}/bin/systemctl \
           --machine=edeetee@.host --user is-active --quiet steam-on-demand.service; then
        echo "localLlm: a Steam session is active, not taking the GPU"
        exit 1
      fi
    ''}
    if [ ! -r "${cfg.model}" ]; then
      echo "localLlm: model is not readable: ${cfg.model}" >&2
      echo "localLlm: fetch it with scripts/qwen-model.sh (plans/local-qwen.md §3.1)" >&2
      exit 1
    fi
  '';

  pause = pkgs.writeShellScriptBin "qwen-pause" ''
    touch "${cfg.stateDir}/paused"
    echo "localLlm paused — the service stays down until qwen-resume"
  '';

  resume = pkgs.writeShellScriptBin "qwen-resume" ''
    rm -f "${cfg.stateDir}/paused"
    echo "localLlm resumed — start it with: systemctl start localLlm"
  '';
in
{
  options.localLlm = {
    enable = lib.mkEnableOption "a local llama.cpp server (LAN OpenAI-compatible endpoint)";

    backend = lib.mkOption {
      type = lib.types.enum [
        "vulkan"
        "rocm"
      ];
      default = "vulkan";
      description = ''
        llama.cpp compute backend. On RDNA2, Vulkan wins decode and ROCm wins
        prefill; measure both before choosing (plans/local-qwen.md §2 D2).
      '';
    };

    model = lib.mkOption {
      type = lib.types.nonEmptyStr;
      example = "/mnt/hdd/models/Qwen3.6-35B-A3B-UD-IQ4_XS.gguf";
      description = ''
        Path to the GGUF. Deliberately a string, not `types.path`: a path would
        be copied into the Nix store, and a 20 GiB model in the store has to be
        re-downloaded on every garbage collection.
      '';
    };

    mmproj = lib.mkOption {
      type = lib.types.nullOr lib.types.nonEmptyStr;
      default = null;
      description = "Optional multimodal projector GGUF (enables image input).";
    };

    modelAlias = lib.mkOption {
      type = lib.types.nullOr lib.types.nonEmptyStr;
      default = null;
      description = ''
        Passed as --alias: the name this endpoint reports, so a client's model id
        stays stable when the quant behind it changes.
      '';
    };

    host = lib.mkOption {
      type = lib.types.str;
      default = "0.0.0.0";
      description = ''
        Bind address. The default is what makes this a LAN endpoint. Ignored
        when `socketActivation` is on: the server is then loopback-only behind
        the proxy, which is what the LAN connects to.
      '';
    };

    socketActivation = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Run the server only while somebody is talking to it: `localLlm.socket`
        listens on `port`, `localLlm-proxy.service` starts the server on the
        first connection and exits after `idleExitSeconds` without one, and the
        server (`StopWhenUnneeded`) then exits too, returning **all** of its
        VRAM to the TV.

        The measured case for it: `--sleep-idle-seconds` already gives an
        apparently-on-demand endpoint, but a sleeping server still holds
        ~0.57 GiB of VRAM for its context, plus a process and a port. Only a
        process that has exited holds nothing.

        It needs the proxy because `llama-server` has no systemd socket
        support (no `LISTEN_FDS` in the binary, verified on llama-cpp-8983), so
        it binds a private `backendPort` while systemd keeps the public socket.

        Turn this off to go back to an always-resident server that sleeps.
      '';
    };

    backendPort = lib.mkOption {
      type = lib.types.port;
      default = 18080;
      description = ''
        Loopback port the server binds when `socketActivation` is on. Must
        differ from `port` and from anything else on the box (8081 is Kodi's
        JSON-RPC, 8080 is the public one).
      '';
    };

    idleExitSeconds = lib.mkOption {
      type = lib.types.ints.positive;
      default = 60;
      description = ''
        How long the proxy waits without a connection before it exits and takes
        the server with it. Only applies when `socketActivation` is on. Raise it
        if a client opens a connection per request and would otherwise pay the
        model load every time.
      '';
    };

    sleepIdleSeconds = lib.mkOption {
      type = lib.types.nullOr lib.types.ints.positive;
      default = null;
      description = ''
        Passed as --sleep-idle-seconds: the server sleeps after this many idle
        seconds and wakes on the next request. This is the knob that makes the
        model "available but not running" — the first prompt after a sleep pays
        a full reload of the weights.
      '';
    };

    port = lib.mkOption {
      type = lib.types.port;
      default = 8080;
    };

    contextSize = lib.mkOption {
      type = lib.types.ints.positive;
      default = 16384;
      description = ''
        Context window. On homeserver-edt this is limited by KV cache memory,
        not by the model: ~24 GB of usable weights+KV pool at 4-bit.
      '';
    };

    parallel = lib.mkOption {
      type = lib.types.ints.positive;
      default = 1;
      description = "Server slots. 1 on any host whose RAM is smaller than the model.";
    };

    kvQuant = lib.mkOption {
      type = lib.types.enum [
        "f16"
        "q8_0"
      ];
      default = "q8_0";
      description = ''
        KV cache type. q8_0 is close to free in quality; do not go below it —
        q4 KV specifically degrades long-context retrieval.
      '';
    };

    cpuMoeLayers = lib.mkOption {
      type = lib.types.nullOr lib.types.ints.unsigned;
      default = null;
      example = 16;
      description = ''
        Passed as --n-cpu-moe: keep the first N layers' routed experts in system
        RAM, which is how a model larger than VRAM runs at all. Raise it when
        the server OOMs on the GPU, lower it when prefill is too slow.
      '';
    };

    guardAgainstSteam = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Refuse to start while a Steam session is running.";
    };

    user = lib.mkOption {
      type = lib.types.str;
      default = "llama";
    };

    group = lib.mkOption {
      type = lib.types.str;
      default = "llama";
    };

    stateDir = lib.mkOption {
      type = lib.types.str;
      default = "/var/lib/llama";
      description = ''
        Writable state: the `paused` flag, HOME and the shader/KV cache. Must be
        a dedicated directory — a tmpfiles rule chowns it (AGENTS.md rule 1).
      '';
    };

    extraArgs = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Extra llama-server arguments, appended last.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = !(lib.hasPrefix "/nix/store" cfg.model);
        message = "localLlm.model must not live in the Nix store (a 20 GiB GGUF would be re-fetched on every GC).";
      }
      {
        assertion = !cfg.socketActivation || cfg.backendPort != cfg.port;
        message = "localLlm.backendPort must differ from localLlm.port: with socketActivation on, systemd holds `port` for the whole uptime and the backend would fail with EADDRINUSE.";
      }
    ];

    users.users.${cfg.user} = {
      isSystemUser = true;
      group = cfg.group;
      # /dev/dri and /dev/kfd
      extraGroups = [
        "render"
        "video"
      ];
      home = cfg.stateDir;
    };
    users.groups.${cfg.group} = { };

    # Group `users` so the login account can create/remove the pause flag
    # without sudo.
    systemd.tmpfiles.rules = [
      "d ${cfg.stateDir} 2775 ${cfg.user} users - -"
    ];

    environment.systemPackages = [
      pause
      resume
    ];

    systemd.services.localLlm = {
      description = "Local LLM endpoint (llama.cpp server, ${cfg.backend})";
      # Not started at boot when it is socket-activated: the listener is, and it
      # pulls the server up on the first connection.
      wantedBy = lib.mkIf (!cfg.socketActivation) [ "multi-user.target" ];
      wants = [ "network-online.target" ];
      after = [ "network-online.target" ];
      # /mnt/hdd is a `nofail` mount: without this the started unit would read a
      # model path on the root filesystem that does not exist.
      unitConfig.RequiresMountsFor = [ (dirOf cfg.model) ];
      # The proxy is the only thing that wants this unit, so when it exits the
      # server — and every byte of its VRAM — goes with it. NOTE: any future
      # `wants = [ "localLlm.service" ]` elsewhere (qwenLoop had one) would keep
      # it "needed" forever and defeat this; point such units at the socket
      # instead.
      unitConfig.StopWhenUnneeded = cfg.socketActivation;

      environment = {
        HOME = cfg.stateDir;
        XDG_CACHE_HOME = "${cfg.stateDir}/cache";
      }
      // backendEnv;

      serviceConfig = {
        Type = "simple";
        User = cfg.user;
        Group = cfg.group;
        SupplementaryGroups = [
          "render"
          "video"
        ];
        ExecStartPre = guard;
        ExecStart = "${package}/bin/llama-server ${lib.escapeShellArgs args}";

        # A 20 GiB model load is slow; do not let systemd decide it hung.
        TimeoutStartSec = 600;
        Restart = "on-failure";
        RestartSec = 30;
        StartLimitBurst = 3;
        StartLimitIntervalSec = 900;
        LimitNOFILE = 65536;

        ProtectSystem = "strict";
        ProtectHome = true;
        PrivateTmp = true;
        NoNewPrivileges = true;
        ReadWritePaths = [ cfg.stateDir ];
      };
    };

    # ── On-demand front door ────────────────────────────────────────────────
    # llama-server cannot inherit a socket from systemd (no LISTEN_FDS), so the
    # standard arrangement is used instead: systemd owns the public socket,
    # `systemd-socket-proxyd` receives the connection already queued, starts the
    # backend, waits for it to accept, then relays.
    #
    # Why a proxy at all, rather than just binding 8080: systemd keeps the
    # listening socket bound for the whole life of the box, so a backend that
    # also tried to bind 8080 would die with EADDRINUSE. Hence backendPort.
    #
    # The client sees what it wants: connect succeeds immediately, first byte is
    # slow. It never sees "connection refused" on a cold start, which is what a
    # plain `systemctl stop` would produce.
    systemd.sockets.localLlm = lib.mkIf cfg.socketActivation {
      description = "Local LLM endpoint socket (activates the server on demand)";
      wantedBy = [ "sockets.target" ];
      listenStreams = [ "${cfg.host}:${toString cfg.port}" ];
      socketConfig = {
        # Default would be localLlm.service, i.e. the backend itself, which
        # cannot take the fd.
        Service = "localLlm-proxy.service";
      };
    };

    systemd.services.localLlmProxy = lib.mkIf cfg.socketActivation {
      description = "Start the local LLM on the first connection and stop it on the last";
      requires = [ "localLlm.service" ];
      after = [ "localLlm.service" ];
      serviceConfig = {
        Type = "simple";
        # `Requires=` + `After=` only means the unit was *exec'd*, and Type=simple
        # says nothing about readiness — proxyd would connect too early and reset
        # the client. So wait for the port to accept. 600 s matches
        # TimeoutStartSec above: a cold load of 16.5 GiB is minutes, not seconds.
        ExecStartPre = pkgs.writeShellScript "localLlm-wait-ready" ''
          for _ in $(seq 1 300); do
            if exec 3<>/dev/tcp/${effectiveHost}/${toString effectivePort} 2>/dev/null; then
              exit 0
            fi
            sleep 2
          done
          echo "localLlm: backend never accepted on ${effectiveHost}:${toString effectivePort}" >&2
          exit 1
        '';
        ExecStart = "${config.systemd.package}/lib/systemd/systemd-socket-proxyd --exit-idle-time=${toString cfg.idleExitSeconds} ${effectiveHost}:${toString effectivePort}";
        # The socket re-triggers this unit; a restart loop would only re-run a
        # model load that just failed.
        Restart = "no";
      };
    };
  };
}
