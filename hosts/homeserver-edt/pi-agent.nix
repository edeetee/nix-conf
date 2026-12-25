# The pi agent's user-level configuration on this host.
#
# `~/.pi/agent` is a whole-directory symlink straight into the repo checkout
# (`hosts/homeserver-edt/pi-agent`), so editing a file there edits the repo file
# live, no rebuild — the same whole-dir convention the Mac gets from
# home-manager. Declaring it here with tmpfiles `L+` (create the link, replace
# whatever was there) means a wiped home or a fresh clone gets it back.
#
# Shared files inside that directory (`AGENTS.md`, `extensions/budget.ts`,
# `extensions/idle-compact.ts`) are in-repo symlinks to `home/pi-agent/...`, the
# single source of truth for both the server and the Macs
# (`darwin/home.nix` links the same files from there). Server-specific
# `settings.json` / `models.json` stay plain tracked files here.
{ ... }:
{
  # Whole-dir links into the repo. The shared `.config` dirs this host does not
  # otherwise own: `~/.config/zed` is a real directory on the server, so it is
  # deliberately not listed.
  systemd.tmpfiles.rules = [
    "L+ /home/edeetee/.pi/agent - - - - /home/edeetee/dev/nix-conf/hosts/homeserver-edt/pi-agent"
    "L+ /home/edeetee/.config/ghostty - - - - /home/edeetee/dev/nix-conf/.config/ghostty"
    "L+ /home/edeetee/.config/jj - - - - /home/edeetee/dev/nix-conf/.config/jj"
    "L+ /home/edeetee/.config/jjui - - - - /home/edeetee/dev/nix-conf/.config/jjui"
    "L+ /home/edeetee/.config/kitty - - - - /home/edeetee/dev/nix-conf/.config/kitty"
  ];
}
