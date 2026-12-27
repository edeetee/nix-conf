# Server home page: the portal on port 80 (nginx proxies to this app).
#
# Auto-discovers every listening TCP port that answers HTTP, then overlays
# name / icon / description / group from the live repo file
# hosts/homeserver-edt/server-home/catalog.json (edited with `server-home-set`).
# See hosts/homeserver-edt/server-home/README.md for the schema and rules.
{ config, pkgs, lib, ... }:

let
  port = 8082;
  # Read live from the checkout so agent/user catalog edits appear on refresh
  # without a rebuild (the deployed app files themselves come from the store).
  catalogFile = "/home/edeetee/dev/nix-conf/hosts/homeserver-edt/server-home/catalog.json";

  serverHomeSet = pkgs.writeShellScriptBin "server-home-set" ''
    export SERVER_HOME_CATALOG="${catalogFile}"
    exec ${pkgs.python3}/bin/python3 ${./server-home/catalog-set.py} "$@"
  '';
in
{
  environment.systemPackages = [ serverHomeSet ];

  systemd.services.server-home = {
    description = "Server home page (auto-discovered web services)";
    wantedBy = [ "multi-user.target" ];
    after = [ "network-online.target" "tailscaled.service" ];
    wants = [ "network-online.target" ];
    serviceConfig = {
      Type = "simple";
      User = "edeetee";
      Group = "users";
      WorkingDirectory = "/home/edeetee";
      Environment = [
        "HOME=/home/edeetee"
        "PATH=${pkgs.bun}/bin:${pkgs.iproute2}/bin:${pkgs.tailscale}/bin:${pkgs.coreutils}/bin"
        "SERVER_HOME_PORT=${toString port}"
        "SERVER_HOME_HOST=127.0.0.1"
        "SERVER_HOME_CATALOG=${catalogFile}"
        "SERVER_HOME_SS=${pkgs.iproute2}/bin/ss"
        "SERVER_HOME_TAILSCALE=${pkgs.tailscale}/bin/tailscale"
      ];
      ExecStart = "${pkgs.bun}/bin/bun ${./server-home}/app.ts";
      Restart = "always";
      RestartSec = 2;
      MemoryMax = "384M";
    };
  };
}
