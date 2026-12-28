# budget-proxy on macOS: local OpenAI-compatible proxy (budget injection +
# transparent context compaction) in front of DeepSeek, plus the `budget` CLI.
# Same script as the server's hosts/homeserver-edt/budget-proxy.nix; state is
# per-machine in ~/.local/state/budget-proxy/state.json.
{ config, pkgs, ... }:
let
  repo = "${config.home.homeDirectory}/dev/nix-conf";
  node = pkgs.nodejs_24;
in
{
  launchd.agents.budget-proxy = {
    enable = true;
    config = {
      ProgramArguments = [
        "${node}/bin/node"
        "${repo}/harness/proxy/budget-proxy.js"
      ];
      WorkingDirectory = repo;
      RunAtLoad = true;
      KeepAlive = true;
      EnvironmentVariables = {
        BUDGET_PROXY_PORT = "8798";
        BUDGET_PROXY_DEFAULT_USD = "0.05";
        BUDGET_PROXY_COMPACT_AT_TOKENS = "24000";
        BUDGET_PROXY_KEEP_TOKENS = "8000";
        BUDGET_PROXY_COMPACT_INCREMENT_TOKENS = "6000";
      };
      StandardOutPath = "${config.home.homeDirectory}/Library/Logs/budget-proxy.log";
      StandardErrorPath = "${config.home.homeDirectory}/Library/Logs/budget-proxy.err.log";
    };
  };

  home.packages = [
    (pkgs.writeShellScriptBin "budget" ''
      exec ${node}/bin/node ${repo}/harness/proxy/budget-cli.js "$@"
    '')
  ];
}
