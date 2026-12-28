{username, homeDirectory, karabinerSource ? null, gitEmail ? null, hammerspoon ? false}: { config, lib, ... }:

let
  nixConfDir = "${homeDirectory}/dev/nix-conf";

  # Auto-symlink each directory in .config/ to the nix-conf repo
  managedConfigs = builtins.readDir ../.config;
  configDirs = lib.filterAttrs (_: type: type == "directory") managedConfigs;
  configSymlinks = lib.mapAttrs' (name: _: lib.nameValuePair
    ".config/${name}"
    { source = config.lib.file.mkOutOfStoreSymlink "${nixConfDir}/.config/${name}"; }
  ) configDirs;

  # Every file under darwin/pi-agent/skills/ (cmux, cmux-workspace,
  # cmux-browser, cmux-markdown, cmux-settings — upstream manaflow-ai/cmux)
  # symlinked into ~/.pi/agent/skills/ with the same relative layout.
  #
  # The tree is walked through the *in-repo* path (under a flake evaluation that
  # is the store copy), because `builtins.readDir` on an absolute host path is
  # forbidden in pure evaluation mode — which is what `darwin-rebuild switch
  # --flake` uses, and it broke the build. Only the symlink targets point back at
  # the live checkout, through mkOutOfStoreSymlink, so edits still apply without
  # a rebuild.
  piSkillEntries = let
    skillsRoot = "${nixConfDir}/darwin/pi-agent/skills";
    walk = dir: rel: builtins.concatLists (map (name: let
      childRel = if rel == "" then name else "${rel}/${name}";
    in if (builtins.readDir dir).${name} == "directory"
       then walk (dir + "/${name}") childRel
       else [ { name = ".pi/agent/skills/${childRel}"; value = { source = config.lib.file.mkOutOfStoreSymlink "${skillsRoot}/${childRel}"; }; } ])
      (builtins.attrNames (builtins.readDir dir)));
  in builtins.listToAttrs (walk ../darwin/pi-agent/skills "");
in
{
  imports = [
    # budget-injecting + compacting proxy on 127.0.0.1:8798 + `budget` CLI.
    ./budget-proxy.nix
    # magnet: URLs → `transmission-remote -a` on the homeserver.
    ./magnet-handler.nix
    # `llm-name`: a 1.7B GGUF for naming things in a few words (herdr autoname).
    ./local-llm.nix
  ];

  home.username = lib.mkForce username;
  home.homeDirectory = lib.mkForce homeDirectory;
  home.stateVersion = "25.05";

  programs.home-manager.enable = true;

  home.activation.checkNixConfRepo = lib.hm.dag.entryBefore [ "linkGeneration" ] ''
    if [ ! -d "${nixConfDir}" ]; then
      echo "ERROR: nix-conf repo not found at ${nixConfDir}" >&2
      echo "Clone it first, or update the path." >&2
      exit 1
    fi
  '';

  home.file = configSymlinks // piSkillEntries // lib.optionalAttrs hammerspoon {
    # Out-of-store symlinks so edits apply live, no rebuild
    ".hammerspoon/init.lua".source =
      config.lib.file.mkOutOfStoreSymlink "${nixConfDir}/darwin/hammerspoon/init.lua";
    # Add this directory once in Raycast: Settings → Extensions → + → Add Script Directory
    ".config/raycast-scripts".source =
      config.lib.file.mkOutOfStoreSymlink "${nixConfDir}/darwin/raycast-scripts";
  } // {
    ".hushlogin".text = "";

    ".gitconfig" = if gitEmail != null then {
      text =
        let gitconfigContent = builtins.readFile ../home/.gitconfig;
        in lib.replaceStrings
          ["email = dev@edt.nz"]
          ["email = ${gitEmail}"]
          gitconfigContent;
    } else {
      source = ../home/.gitconfig;
    };

    # home.file.".config/karabiner/karabiner.json" = lib.mkIf (karabinerSource != null) {
    #   source = karabinerSource;
    # };

    # pi config files symlinked from the repo (edits write back and sync via git).
    # Runtime state (sessions/, auth.json, models-store.json, npm/, installed
    # extensions) lives in the real ~/.pi/agent dir, never in the repo.
    ".pi/agent/settings.json".source =
      config.lib.file.mkOutOfStoreSymlink "${nixConfDir}/home/pi-agent/settings.json";
    ".pi/agent/models.json".source =
      config.lib.file.mkOutOfStoreSymlink "${nixConfDir}/home/pi-agent/models.json";
    ".pi/agent/AGENTS.md".source =
      config.lib.file.mkOutOfStoreSymlink "${nixConfDir}/home/pi-agent/AGENTS.md";
    ".pi/web-search.json".source =
      config.lib.file.mkOutOfStoreSymlink "${nixConfDir}/home/pi-agent/web-search.json";
    ".pi/agent/extensions/cmux-sidebar.ts".source =
      config.lib.file.mkOutOfStoreSymlink "${nixConfDir}/darwin/pi-agent/extensions/cmux-sidebar.ts";
    ".pi/agent/extensions/cmux-messaging.ts".source =
      config.lib.file.mkOutOfStoreSymlink "${nixConfDir}/darwin/pi-agent/extensions/cmux-messaging.ts";
    ".pi/agent/extensions/compact-bash-call.ts".source =
      config.lib.file.mkOutOfStoreSymlink "${nixConfDir}/home/pi-agent/extensions/compact-bash-call.ts";
    ".pi/agent/extensions/local-model-gate.ts".source =
      config.lib.file.mkOutOfStoreSymlink "${nixConfDir}/darwin/pi-agent/extensions/local-model-gate.ts";
    ".pi/agent/extensions/budget.ts".source =
      config.lib.file.mkOutOfStoreSymlink "${nixConfDir}/home/pi-agent/extensions/budget.ts";
    ".pi/agent/extensions/idle-compact.ts".source =
      config.lib.file.mkOutOfStoreSymlink "${nixConfDir}/home/pi-agent/extensions/idle-compact.ts";

    # cmux-session.ts (official hook extension) is generated by
    # `cmux hooks pi install` into ~/.pi/agent/extensions/ — not managed here.

    "Library/Services/ghostty_finder.workflow".source = ./ghostty_finder.workflow;

    # home.file."Library/Preferences/eu.exelban.Stats.plist".source = ./Stats.plist;
  };
}