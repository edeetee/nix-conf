# goose (Block) — lightweight Rust coding agent, CLI + TUI + headless `goose run`.
#
# Candidate pi replacement / MausBot engine. Nix installs the upstream binary
# (pkgs.goose); DeepSeek is wired through goose's deepseek provider with the
# existing sops key. Shared behavioural rules live in harness/hints.md, linked
# as ~/.config/goose/.goosehints (goose's AGENTS.md).
{ config, pkgs, lib, goosePackage, ... }:
let
  repo = "/home/edeetee/dev/nix-conf";
  # ACP entrypoint for MausBot's customAcp driver; sets the same env as the
  # interactive profile because MausBot strips foreign provider keys from
  # spawned CLIs.
  gooseAcp = pkgs.writeShellScriptBin "goose-acp" ''
    export GOOSE_PROVIDER="openai"
    export GOOSE_MODEL="deepseek-chat"
    export OPENAI_HOST="http://127.0.0.1:8798"
    export OPENAI_BASE_PATH="v1/chat/completions"
    export GOOSE_MAX_TURNS="50"
    export GOOSE_MODE="auto"
    export GOOSE_BUDGET_USD="0.05"
    export GOOSE_BUDGET_TOOL_CALLS="100"
    export GOOSE_AUTO_COMPACT_THRESHOLD="0.2"
    export OPENAI_API_KEY="$(< ${config.sops.secrets.deepseek-api-key.path})"
    export DEEPSEEK_API_KEY="$OPENAI_API_KEY"
    # MausBot probes the CLI with --version before starting ACP
    if [ "''${1:-}" = "--version" ]; then exec ${goosePackage}/bin/goose --version; fi
    exec ${goosePackage}/bin/goose acp "$@"
  '';
in
{
  # pkgs.goose is the pressly database-migration tool; Block's agent CLI is
  # pkgs.goose-cli. goosePackage comes from nixpkgs-goose (newer than the
  # pinned nixpkgs) so hooks/plugins exist (1.28.0 predates them).
  environment.systemPackages = [ goosePackage gooseAcp ];

  systemd.tmpfiles.rules = [
    "d /home/edeetee/.config/goose 0750 edeetee users -"
    "L+ /home/edeetee/.config/goose/.goosehints - edeetee users - ${repo}/harness/hints.md"
    # goose hook plugins live in ~/.agents/plugins/<name>/; keep the source in
    # harness/goose/plugins so it versions with the rest of the harness rules.
    "d /home/edeetee/.agents 0750 edeetee users -"
    "d /home/edeetee/.agents/plugins 0750 edeetee users -"
    "L+ /home/edeetee/.agents/plugins/budget - edeetee users - ${repo}/harness/goose/plugins/budget"
  ];

  # DEEPSEEK_API_KEY + goose provider/model/turn cap for interactive shells.
  # (For MausBot to spawn goose later, add the same env to the service.)
  environment.etc."profile.d/goose.sh" = {
    text = ''
      # goose has no deepseek provider id in 1.x: use the OpenAI provider with
      # DeepSeek's OpenAI-compatible endpoint.
      export GOOSE_PROVIDER="openai"
      export GOOSE_MODEL="deepseek-chat"
      # via the local budget proxy: injects remaining budget per request and
      # stops gracefully at GOOSE_BUDGET_USD (manage with `budget status`)
      export OPENAI_HOST="http://127.0.0.1:8798"
      export OPENAI_BASE_PATH="v1/chat/completions"
      export GOOSE_MAX_TURNS="50"
      # smart_approve breaks headless tool calls ("Error: not connected");
      # auto is required for `goose run` / MausBot to spawn goose.
      export GOOSE_MODE="auto"
      # budget plugin: tool calls allowed per user prompt (spend proxy)
      export GOOSE_BUDGET_USD="0.05"
      export GOOSE_BUDGET_TOOL_CALLS="100"
      # idle-compact: goose has no idle timer in hooks; compact earlier instead
      # (0.8 default -> 0.2 mirrors pi's idle-compact 20% threshold)
      export GOOSE_AUTO_COMPACT_THRESHOLD="0.2"
      export OPENAI_API_KEY="$(< ${config.sops.secrets.deepseek-api-key.path})"
      export DEEPSEEK_API_KEY="$OPENAI_API_KEY"
    '';
    mode = "0444";
  };
}
