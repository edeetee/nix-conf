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
      export GOOSE_PROVIDER="deepseek"
      export GOOSE_MODEL="deepseek-chat"
      export GOOSE_MAX_TURNS="50"
      export GOOSE_MODE="smart_approve"
      export DEEPSEEK_API_KEY="$(< ${config.sops.secrets.deepseek-api-key.path})"
    '';
    mode = "0444";
  };
}
