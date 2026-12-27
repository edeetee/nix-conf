# budget-proxy — local OpenAI-compatible proxy in front of DeepSeek.
# Injects remaining budget into each request (tail of messages) and stops
# gracefully at the cap; managed with the `budget` CLI. See harness/proxy/.
{ pkgs, ... }:
let
  repo = "/home/edeetee/dev/nix-conf";
  node = pkgs.nodejs_24;
in
{
  systemd.tmpfiles.rules = [
    "d /home/edeetee/.local/state/budget-proxy 0700 edeetee users -"
  ];

  systemd.services.budget-proxy = {
    description = "Local budget-injecting OpenAI proxy for DeepSeek";
    wantedBy = [ "multi-user.target" ];
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    serviceConfig = {
      Type = "simple";
      User = "edeetee";
      Group = "users";
      ExecStart = "${node}/bin/node ${repo}/harness/proxy/budget-proxy.js";
      Restart = "on-failure";
      RestartSec = 3;
      MemoryMax = "128M";
      Nice = 5;
    };
  };

  environment.systemPackages = [
    (pkgs.writeShellScriptBin "budget" ''
      exec ${node}/bin/node ${repo}/harness/proxy/budget-cli.js "$@"
    '')
  ];
}
