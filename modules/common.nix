# Shared configuration for all machines (NixOS + Darwin)
# Takes `hunk` as a module-factory parameter — see flake.nix for the call site.
{ hunk }:
{
  config,
  pkgs,
  lib,
  ...
}:
let
  jjTools = import ../lib/jj-tools { inherit pkgs; };
  hunkPkg = hunk.packages.${pkgs.stdenv.hostPlatform.system}.hunk;
in
{
  # SHELL CONFIGURATION
  environment.systemPackages = with pkgs; [
    nixfmt-classic
    nil
    nixd
    sops
    nodejs
    bun
    git-lfs
    docker-compose
    docker
    yarn
    go
    jjTools.jj-with-sync
    lazyjj
    jjui
    git-absorb
    hunkPkg
    ripgrep
    uv
    golangci-lint
    fzf
    zoxide
    atuin
    postgresql
    # nixsh — `nix shell` that gc-roots every flake ref it fetches, so the
    # nightly nix-gc cannot turn tomorrow's call into a re-download. See the
    # NIX STORE HITS block at the bottom of this file.
    (writeShellScriptBin "nixsh" ''
      set -euo pipefail
      roots="''${XDG_DATA_HOME:-$HOME/.local/share}/nixsh-roots"
      mkdir -p "$roots"
      # Age out roots not used in NIXSH_KEEP_DAYS (default 30). Every use
      # rewrites the link, so its mtime is a last-used stamp; the store paths
      # themselves are collected by the next nix-gc once the link is gone.
      find "$roots" -maxdepth 1 -type l -mtime +"''${NIXSH_KEEP_DAYS:-30}" -delete 2>/dev/null || true
      for a in "$@"; do
        case "$a" in -c|--command|--) break ;; esac
        case "$a" in -*) continue ;; esac
        case "$a" in
          *:*/*|*'#'*)
            nix build --out-link "$roots/''${a//[^A-Za-z0-9._-]/_}" "$a" >/dev/null 2>&1 || true
            ;;
        esac
      done
      exec nix shell "$@"
    '')
  ];

  programs.nix-index-database.comma.enable = true;

  environment.shellAliases = {
    l = "${pkgs.eza}/bin/eza --icons";
    ll = "l -l";
    v = "nvim";
    gemcli = "npx https://github.com/google-gemini/gemini-cli";
    gcam = "git commit -a -m";
    gp = "git push";
    gpf = "git push --force-with-lease";
    gpnv = "git push --no-verify";
    gpfnv = "git push --force-with-lease --no-verify";
    stack-pr = "uv tool run stack-pr";
  };

  environment.interactiveShellInit = ''
    # Source machine-local secrets (not in repo)
    [ -f "$HOME/dev/nix-conf/darwin/secrets" ] && source "$HOME/dev/nix-conf/darwin/secrets"

    export GOPATH="$HOME/go"
    export PATH="$GOPATH/bin:$HOME/.npm-global/bin:$PATH"

    function gop() {
    	git push origin "HEAD:$1"
    }

    function gopf() {
    	git push --force-with-lease origin "HEAD:$1"
    }

    function gopnv() {
    	git push --no-verify origin "HEAD:$1"
    }

    function gopfnv() {
    	git push --force-with-lease --no-verify origin "HEAD:$1"
    }
  '';

  programs.nix-index.enable = true;

  programs.direnv.enable = true;

  # TAILSCALE — the private network (design and open questions: plans/tailscale.md)
  #
  # Shared conf, but *not* a shared client: nix-darwin's `services.tailscale`
  # runs nixpkgs `tailscaled` under the same launchd label
  # (`com.tailscale.tailscaled`) and the same utun as the Tailscale.app the Macs
  # already run, so enabling both on a Mac means two daemons fighting over one
  # socket. The Macs therefore keep the app (darwin/configuration.nix declares it
  # as the brew cask and launches it at login); only the NixOS hosts get the
  # daemon, which is this block.
  #
  # No auth key here on purpose. The node key lives in the daemon's state dir
  # (`/var/lib/tailscale/tailscaled.state`) and survives rebuilds, rollbacks and
  # nix.gc, so `sudo tailscale up` is a one-time act per host, not a secret to
  # put in git. A host that must re-join unattended (SD re-image) adds
  # `authKeyFile` + sops instead — plans/tailscale.md §5.2.
  #
  # `lib.mkIf` on the option (not a conditional import): `imports` are
  # evaluated before module args exist, so a `pkgs`-dependent import here is
  # infinite recursion. `enable` is the one option both modules share, so the
  # guard stays here and the NixOS-only flags (`extraUpFlags`, which nix-darwin's
  # module does not have — an mkIf does not protect a nonexistent option) live
  # with the host that needs them: hosts/homeserver-edt/networking.nix.
  services.tailscale.enable = lib.mkIf (!pkgs.stdenv.isDarwin) true;

  programs.zsh = {
    enable = true;
    enableCompletion = true;

    promptInit = ''
      autoload -Uz compinit
      compinit

      source ${pkgs.zsh-fzf-tab}/share/fzf-tab/fzf-tab.plugin.zsh

      eval "$(${pkgs.starship}/bin/starship init zsh)"
      eval "$(${pkgs.zoxide}/bin/zoxide init zsh)"
      eval "$(${pkgs.atuin}/bin/atuin init zsh --disable-up-arrow)"

      # Ghost-suggest the directory name `z <query>` resolves to, so right-arrow
      # completes a jump never typed in full. The name, never the resolved path:
      # accepting appends the ghost text to the buffer verbatim.
      _zsh_autosuggest_strategy_zoxide() {
        [[ $1 == z' '[^-./~]* ]] || return
        local query=''${1#z } dir
        dir=$(${pkgs.zoxide}/bin/zoxide query --exclude "$PWD" -- ''${(z)query} 2>/dev/null) || return
        [[ ''${dir:t} == "$query"* ]] && typeset -g suggestion="z ''${dir:t}"
      }
      ZSH_AUTOSUGGEST_STRATEGY=(zoxide history)

      # Trail the resolved path, dimmed, after the ghost text. POSTDISPLAY is the
      # only place ZLE renders text past the cursor, and it belongs to the
      # autosuggest plugin, which appends all of it to the buffer on accept —
      # hence the wrapper below, which drops the trail before the plugin sees it.
      autoload -Uz add-zle-hook-widget
      _zoxide_trail() {
        (( $+_zoxide_trail_wrapped )) || { typeset -g _zoxide_trail_wrapped=1; _zoxide_trail_wrap }
        _zoxide_trail_drop

        local query="" dir=""
        [[ $BUFFER == z' '[^-./~]* ]] && query=''${BUFFER#* }
        [[ -n $query ]] && dir=$(${pkgs.zoxide}/bin/zoxide query --exclude "$PWD" -- ''${(z)query} 2>/dev/null)
        [[ -n $dir ]] || return

        typeset -g _zoxide_trail_text="  ''${dir/#$HOME/~}"
        typeset -g _zoxide_trail_hl="$(($#BUFFER + $#POSTDISPLAY)) $(($#BUFFER + $#POSTDISPLAY + $#_zoxide_trail_text)) fg=242"
        POSTDISPLAY+=$_zoxide_trail_text
        region_highlight+=($_zoxide_trail_hl)
      }

      # Accepting a suggestion must not type the trail into the command line.
      _zoxide_trail_drop() {
        [[ -n $_zoxide_trail_text ]] || return
        POSTDISPLAY=''${POSTDISPLAY%"$_zoxide_trail_text"}
        region_highlight=("''${(@)region_highlight:#$_zoxide_trail_hl}")
        _zoxide_trail_text="" _zoxide_trail_hl=""
      }

      _zoxide_trail_wrap() {
        local w
        for w in $ZSH_AUTOSUGGEST_ACCEPT_WIDGETS $ZSH_AUTOSUGGEST_PARTIAL_ACCEPT_WIDGETS; do
          [[ $widgets[$w] == user:* ]] || continue
          zle -N "_zoxide_trail_inner_$w" "''${widgets[$w]#*:}"
          functions[_zoxide_trail_outer_$w]='_zoxide_trail_drop; zle _zoxide_trail_inner_'$w' -- "$@"'
          zle -N "$w" "_zoxide_trail_outer_$w"
        done
      }

      add-zle-hook-widget zle-line-init _zoxide_trail_drop
      add-zle-hook-widget zle-line-pre-redraw _zoxide_trail

      # Async suggestions land from an fd handler, which never runs
      # zle-line-pre-redraw — it would wipe the trail milliseconds after every
      # keystroke. Sync mode keeps both writers of POSTDISPLAY ordered. Deferred
      # to the first precmd because the plugin is sourced after this file.
      autoload -Uz add-zsh-hook
      _zoxide_trail_sync() {
        unset ZSH_AUTOSUGGEST_USE_ASYNC
        add-zsh-hook -d precmd _zoxide_trail_sync
      }
      add-zsh-hook precmd _zoxide_trail_sync

      PATH="$HOME/.cargo/bin:$PATH"
      source <(COMPLETE=zsh jj)

      # comma command-not-found handler
      command_not_found_handler() {
        comma "$@"
      }
    '';
  };

  nixpkgs.config.allowUnfree = true;

  # NIX STORE HITS — `nix shell nixpkgs#pkg` already resolves through the pinned
  # system registry (= the flake's nixpkgs, so identical store paths), but the
  # daily nix-gc deletes anything that is not a gc root: the first fetch of a
  # tool became a re-download the next day (Wine: 15 min, twice).
  #
  # keep-outputs roots the *build* closure of the current system (so tools the
  # config was built with are permanent hits); `nixsh` roots the one-off flake
  # refs fetched at use time. Nothing to maintain by hand — only what is used.
  nix.settings = {
    keep-outputs = true;
    keep-derivations = true;
  };
}
