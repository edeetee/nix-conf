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

  # With the gate the server moves to a private loopback port: the gate owns the
  # public address, so anything else binding it would fail with EADDRINUSE.
  effectiveHost = if cfg.gate then "127.0.0.1" else cfg.host;
  effectivePort = if cfg.gate then cfg.backendPort else cfg.port;

  gatePackage = pkgs.writers.writePython3Bin "localLlm-gate" {
    flakeIgnore = [ "E501" ]; # house style allows long lines
  } (builtins.readFile ./localLlm-gate.py);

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
        when `gate` is on: the server is then loopback-only behind the gate,
        which is what the LAN connects to.
      '';
    };

    gate = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Run the server only while somebody is *using* it: `localLlm-gate.service`
        listens on `port`, and only a request matching `gatePaths` starts the
        server and holds it. `idleExitSeconds` after the last connection closes,
        the gate stops the server, returning **all** of its VRAM.

        The measured case: `--sleep-idle-seconds` already makes the endpoint look
        on-demand, but a sleeping server still holds ~0.57 GiB of VRAM plus a
        process and a port. Only an exited process holds nothing.

        Why not a systemd socket: `localLlm.socket` + `systemd-socket-proxyd`
        starts the model for *any* TCP connection, so a port scan, a health probe
        or a dashboard refresh loads 16.5 GiB and takes the GPU. The gate reads
        the request line before deciding, and answers everything else with a
        small 404. It is also why `llama-server`'s missing LISTEN_FDS support
        does not matter here — a user-space process owns the listening socket.

        Once the model is up, every path is passed through, so `/v1/models`,
        `/health` and friends behave normally.
      '';
    };

    gatePaths = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [
        "/v1/chat/completions"
        "/v1/completions"
        "/v1/embeddings"
        "/completion"
      ];
      description = ''
        POST paths that count as a genuine model request, i.e. the ones allowed
        to start a 16.5 GiB load. Prefix match, so `/v1/chat/completions` covers
        nothing else but `/completion` also covers `/completion/…`.
      '';
    };

    backendPort = lib.mkOption {
      type = lib.types.port;
      default = 18080;
      description = ''
        Loopback port the server binds when `gate` is on. Must differ from `port`
        and from anything else on the box (8081 is Kodi's JSON-RPC, 8080 is the
        public one).
      '';
    };

    idleExitSeconds = lib.mkOption {
      type = lib.types.ints.positive;
      default = 60;
      description = ''
        How long the gate waits with no connection before it stops the server.
        Only applies when `gate` is on. Raise it if a client opens a connection
        per request and would otherwise pay the model load every time.
      '';
    };

    readyTimeout = lib.mkOption {
      type = lib.types.ints.positive;
      default = 900;
      description = ''
        How long the gate waits for the backend port to accept on a cold start.
        A 16.5 GiB load off the HDD is minutes, so this is generous on purpose;
        a client that gives up sooner gets its own timeout, not a dead socket.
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
        assertion = !cfg.gate || cfg.backendPort != cfg.port;
        message = "localLlm.backendPort must differ from localLlm.port: with the gate on, the gate holds `port` for the whole uptime and the backend would fail with EADDRINUSE.";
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
      # Not started at boot when the gate is on: the gate is, and it pulls the
      # server up on the first genuine request.
      wantedBy = lib.mkIf (!cfg.gate) [ "multi-user.target" ];
      wants = [ "network-online.target" ];
      after = [ "network-online.target" ];
      # /mnt/hdd is a `nofail` mount: without this the started unit would read a
      # model path on the root filesystem that does not exist.
      unitConfig.RequiresMountsFor = [ (dirOf cfg.model) ];
      # Deliberately NOT StopWhenUnneeded: the gate starts this unit without a
      # Requires=/Wants= edge (it cannot, or the model would load before any
      # request was read), and StopWhenUnneeded would then stop it immediately.
      # The gate stops it after `idleExitSeconds` instead.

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

    # ── The gate ────────────────────────────────────────────────────────────
    # Replaces systemd socket activation because a socket cannot tell a port scan
    # from a completion request: it starts the model for either. This process
    # reads the request line first (modules/nixos/localLlm-gate.py says how), and
    # costs a few MB of RSS and no VRAM while idle.
    systemd.services.localLlmGate = lib.mkIf cfg.gate {
      description = "Local LLM on-demand gate (a model request starts the server)";
      wantedBy = [ "multi-user.target" ];
      wants = [ "network-online.target" ];
      after = [ "network-online.target" ];
      path = [ config.systemd.package ];
      serviceConfig = {
        Type = "simple";
        ExecStart = lib.escapeShellArgs (
          [
            "${gatePackage}/bin/localLlm-gate"
            "--listen-host"
            cfg.host
            "--listen-port"
            (toString cfg.port)
            "--backend-host"
            effectiveHost
            "--backend-port"
            (toString cfg.backendPort)
            "--idle-exit"
            (toString cfg.idleExitSeconds)
            "--ready-timeout"
            (toString cfg.readyTimeout)
            "--systemctl"
            "${config.systemd.package}/bin/systemctl"
          ]
          ++ lib.concatMap (path: [ "--allow" path ]) cfg.gatePaths
        );
        # A gate that dies takes the endpoint with it, and its whole job is being
        # there when a client connects.
        Restart = "always";
        RestartSec = 2;
      };
    };
  };
}
