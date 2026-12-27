# property-search: private house-hunting web UI (Bun + SQLite) on the LAN.
#
# Source lives in ~/dev/property-search; the repo owns the app, this module owns
# only the always-on service and its port. Trade Me scraping works with no
# credentials; if API keys are added later, put them in a sops secret and an
# EnvironmentFile here rather than in the repo.
{ config, pkgs, lib, ... }:

let
  port = 8090;
  appDir = "/home/edeetee/dev/property-search";
in
{
  # Firewall is currently off, so this documents intent and keeps working if it
  # is switched on.
  networking.firewall.allowedTCPPorts = [ port ];

  systemd.services.property-search = {
    description = "property-search local web UI (Bun + SQLite)";
    wantedBy = [ "multi-user.target" ];
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    serviceConfig = {
      Type = "simple";
      User = "edeetee";
      Group = "users";
      WorkingDirectory = appDir;
      Environment = [
        "HOME=/home/edeetee"
        "HOST=0.0.0.0"
        "PORT=${toString port}"
        "PROPERTY_SEARCH_DB=${appDir}/data/property-search.sqlite"
      ];
      ExecStart = "${pkgs.bun}/bin/bun run app/server.ts";
      Restart = "always";
      RestartSec = 3;
    };
  };
}
