# goose (Block) — lightweight Rust coding agent, CLI + TUI + headless `goose run`.
#
# Candidate pi replacement / MausBot engine. Nix installs the upstream binary
# (pkgs.goose); DeepSeek is wired through goose's deepseek provider with the
# existing sops key. Shared behavioural rules live in harness/hints.md, linked
# as ~/.config/goose/.goosehints (goose's AGENTS.md).
{ config, pkgs, lib, ... }:
let
  repo = "/home/edeetee/dev/nix-conf";
in
{
  # pkgs.goose is the pressly database-migration tool; Block's agent CLI is
  # pkgs.goose-cli.
  environment.systemPackages = [ pkgs.goose-cli ];

  systemd.tmpfiles.rules = [
    "d /home/edeetee/.config/goose 0750 edeetee users -"
    "L+ /home/edeetee/.config/goose/.goosehints - edeetee users - ${repo}/harness/hints.md"
  ];

  # DEEPSEEK_API_KEY + goose provider/model/turn cap for interactive shells.
  # (For MausBot to spawn goose later, add the same env to the service.)
  environment.etc."profile.d/goose.sh" = {
    text = ''
      # goose has no deepseek provider id in 1.x: use the OpenAI provider with
      # DeepSeek's OpenAI-compatible endpoint.
      export GOOSE_PROVIDER="openai"
      export GOOSE_MODEL="deepseek-chat"
      export OPENAI_HOST="https://api.deepseek.com"
      export OPENAI_BASE_PATH="v1/chat/completions"
      export GOOSE_MAX_TURNS="50"
      export GOOSE_MODE="smart_approve"
      export OPENAI_API_KEY="$(< ${config.sops.secrets.deepseek-api-key.path})"
      export DEEPSEEK_API_KEY="$OPENAI_API_KEY"
    '';
    mode = "0444";
  };
}
