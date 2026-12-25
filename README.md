# nix-conf

NixOS + nix-darwin configuration for the machines in this house: `homeserver-edt`
(the NixOS server), `rpi3b`, `sink-pi` (a split flake) and the MacBooks.

## Start here

- **`AGENTS.md`** — the rules and gotchas for working in this repo: deployment
  (`nixup` / `nixos-deploy`), secrets, tmpfiles side effects, and the Nix store /
  GC conventions. Read it before changing anything. It also documents the full
  tree layout.
- **`home/`** — the user-level files shared by every host: `home/.gitconfig`,
  `home/pi-agent/{settings,models}.json`,
  `home/pi-agent/extensions/{budget,compact-bash-call,idle-compact}.ts`, and
  `home/pi-agent/AGENTS.md` (installed as `~/.pi/agent/AGENTS.md`, the
  cross-repo agent instructions). The Macs link them from `darwin/home.nix`
  (home-manager); the server links them with `systemd.tmpfiles.rules` `L+` in
  `hosts/homeserver-edt/pi-agent.nix`. **Do not hand-create symlinks in `~` for
  anything that belongs there** — add it to those declarations so a fresh home
  or a wiped machine gets it back.
- **`.config/`** — shared dotfiles (`ghostty`, `jj`, `jjui`, `kitty`, `zed`),
  linked whole-directory on both sides the same way.
- `hosts/*/` — per-machine NixOS modules. `modules/` — shared NixOS/Darwin
  modules. `darwin/` — macOS-only config (hammerspoon, karabiner, raycast,
  cmux, …). `scripts/` — helper scripts, each file's opening comment is its
  usage block.

Originally based on
[nix-starter-configs](https://github.com/Misterio77/nix-starter-configs/tree/main/standard).
