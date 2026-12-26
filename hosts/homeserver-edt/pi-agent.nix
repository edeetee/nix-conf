# The pi agent's user-level configuration on this host.
#
# `~/.pi/agent` is a whole-directory symlink straight into the repo checkout
# (`hosts/homeserver-edt/pi-agent`), so editing a file there edits the repo file
# live, no rebuild — the same whole-dir convention the Mac gets from
# home-manager. Declaring it here with tmpfiles `L+` (create the link, replace
# whatever was there) means a wiped home or a fresh clone gets it back.
#
# Shared files inside that directory (`AGENTS.md`, `settings.json`,
# `models.json`, `extensions/{budget,compact-bash-call,idle-compact}.ts`) are
# in-repo symlinks to `home/pi-agent/...`, the single source of truth for both
# the server and the Macs (`darwin/home.nix` links the same files from there).
# `auth.json`, `sessions/`, `npm/`, `models-store.json`, `crashes.json` are the
# agent's own runtime state and stay untracked in the same directory.
{ ... }:
{
  # Whole-dir links into the repo. Every shared `.config` dir is linked; `zed`
  # was an empty real directory on the server and is now shared like the rest.
  systemd.tmpfiles.rules = [
    "L+ /home/edeetee/.pi/agent - - - - /home/edeetee/dev/nix-conf/hosts/homeserver-edt/pi-agent"
    "L+ /home/edeetee/.pi/web-search.json - - - - /home/edeetee/dev/nix-conf/home/pi-agent/web-search.json"
    "L+ /home/edeetee/.config/ghostty - - - - /home/edeetee/dev/nix-conf/.config/ghostty"
    "L+ /home/edeetee/.config/jj - - - - /home/edeetee/dev/nix-conf/.config/jj"
    "L+ /home/edeetee/.config/jjui - - - - /home/edeetee/dev/nix-conf/.config/jjui"
    "L+ /home/edeetee/.config/kitty - - - - /home/edeetee/dev/nix-conf/.config/kitty"
    "L+ /home/edeetee/.config/zed - - - - /home/edeetee/dev/nix-conf/.config/zed"

    # Other user-level files shared with the Macs instead of hand-maintained
    # per host: the git config (email overridden per host in
    # ~/.gitconfig.local, which the shared file includes last) and ~/.hushlogin.
    "L+ /home/edeetee/.gitconfig - - - - /home/edeetee/dev/nix-conf/home/.gitconfig"
    "C+ /home/edeetee/.gitconfig.local 0644 edeetee users - /home/edeetee/dev/nix-conf/hosts/homeserver-edt/gitconfig.local"
    "f /home/edeetee/.hushlogin 0644 edeetee users -"
  ];
}
