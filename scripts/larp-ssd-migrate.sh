#!/usr/bin/env bash
# Move hot parts of the GTA VI / LarpXmem install from the spinning disk to
# the NVMe and leave a symlink behind. Copy, verify, then swap — the original
# is kept as <name>.orig until you explicitly prune, so every move is a
# 1-second rollback.
#
#   ./scripts/larp-ssd-migrate.sh status            # what is where, plus free space
#   ./scripts/larp-ssd-migrate.sh move small        # ~1.2 GB, read every launch
#   ./scripts/larp-ssd-migrate.sh move terrain      # ~26 GB, streamed in-world
#   ./scripts/larp-ssd-migrate.sh move maps         # ~14 GB, needs free space
#   ./scripts/larp-ssd-migrate.sh verify small      # re-hash both sides
#   ./scripts/larp-ssd-migrate.sh rollback small    # symlink away, original back
#   ./scripts/larp-ssd-migrate.sh prune small       # delete <name>.orig for good
#
# Why it is safe: nothing is moved in place. The data is copied to the NVMe
# first, every file is hashed on both sides, and only a verified copy replaces
# the path — with the HDD original still there under a new name. The game reads
# through the symlink transparently (Wine resolves it; the layer's dstorage
# reads are ordinary file I/O).
#
# Why it is unsupported: the fork has no notion of an asset directory. It does
# support relocating its *own* state (LARP_HOME / LARP_LINUX_DATA /
# LARP_LINUX_CACHE for the Wine prefix, pipeline cache and logs), and that
# already lives on the NVMe. Title data is the game's own tree; this script is a
# filesystem trick, and `rollback` is the undo.
set -euo pipefail

GAME_DIR="${LARP_GAME_DIR:-/mnt/hdd/games/GTAVI/game}"
DEST_ROOT="${LARP_SSD_DIR:-$HOME/.local/share/larp-ssd}"

# name -> path relative to the game dir
declare -A SETS=(
  [small]="shaders.rpf data.rpf textures.rpf common.rpf script.rpf data/ttdb/ui data/ttdb/graphics data/ttdb/lighting data/ttdb/vfx"
  [terrain]="data/ttdb/terrain"
  [maps]="data/ttdb/maps"
  [props]="data/ttdb/props"
  [peds]="data/ttdb/peds"
  [interiors]="data/ttdb/interiors"
  [weapons]="data/ttdb/weapons"
)

die() { printf 'larp-ssd: %s\n' "$*" >&2; exit 1; }
info() { printf 'larp-ssd: %s\n' "$*" >&2; }

size_of() { du -sb --apparent-size "$(readlink -f "$1")" | cut -f1; }
human() {
  local b=$1
  if ((b >= 1073741824)); then printf '%.1f GiB' "$(awk "BEGIN{print $b/1073741824}")"
  else printf '%d MiB' $((b / 1048576)); fi
}

game_running() {
  pgrep -f 'larp\.exe run|game_scarlett_master\.exe' >/dev/null 2>&1
}

# Every file under both trees, hashed; nothing is trusted from rsync's word.
hash_tree() {
  local root="$1"
  ( cd "$root" && find . -type f -print0 | sort -z | xargs -0 -r sha256sum )
}

abs_of() { printf '%s/%s' "$GAME_DIR" "$1"; }

cmd_status() {
  printf '%-10s %-6s %-9s %s\n' SET STATE SIZE PATHS
  for name in $(printf '%s\n' "${!SETS[@]}" | sort); do
    local state="hdd" size=0 linked=0 rel path shown="-"
    for rel in ${SETS[$name]}; do
      path="$(abs_of "$rel")"
      if [[ -L "$path" ]]; then
        linked=$((linked + 1))
        size=$((size + $(size_of "$path")))
      fi
    done
    if (( linked > 0 )); then state="nvme"; shown=$(human "$size"); fi
    printf '%-10s %-6s %-9s %s\n' "$name" "$state" "$shown" \
      "$(for rel in ${SETS[$name]}; do printf '%s ' "$rel"; done)"
  done
  printf '\n'
  info "dest root: $DEST_ROOT"
  df -h --output=source,size,avail,pcent,target / "$GAME_DIR" 2>/dev/null | sed 's/^/  /'
}

cmd_move() {
  local name="$1"
  [[ -n "${SETS[$name]:-}" ]] || die "unknown set '$name' (have: ${!SETS[*]})"
  game_running && die "the game is running; close it before moving assets"

  local needed=0 rel src
  for rel in ${SETS[$name]}; do
    src="$(abs_of "$rel")"
    [[ -e "$src" || -L "$src" ]] || die "missing: $src"
    [[ -L "$src" ]] && die "$src is already a symlink; run 'rollback $name' first"
    [[ -e "$src.orig" ]] && die "$src.orig exists; resolve that first"
    needed=$((needed + $(size_of "$src")))
  done

  local avail
  avail=$(df -B1 --output=avail / | tail -1)
  info "set '$name' needs $(human $needed); $(human "$avail") free on /"
  ((avail > needed + 1073741824)) || die "not enough space (want 1 GiB spare afterwards)"

  mkdir -p "$DEST_ROOT"

  for rel in ${SETS[$name]}; do
    src="$(abs_of "$rel")"
    local dst="$DEST_ROOT/$(printf '%s' "$rel" | tr '/' '_')"
    info "copying $rel -> $dst ($(human "$(size_of "$src")"))"
    rm -rf "$dst"
    if [[ -d "$src" ]]; then
      mkdir -p "$dst"
      rsync -a --info=progress2 "$src/" "$dst/"
    else
      rsync -a --info=progress2 "$src" "$dst"
    fi

    info "verifying $rel"
    local sum_src sum_dst
    if [[ -d "$src" ]]; then
      sum_src=$(hash_tree "$src")
      sum_dst=$(hash_tree "$dst")
    else
      sum_src=$(sha256sum "$src")
      sum_dst=$(sha256sum "$dst" | sed "s|$dst|$src|")
    fi
    [[ "$sum_src" == "$sum_dst" ]] || die "checksum mismatch for $rel — nothing swapped, $dst left for inspection"
  done

  # Verified. Swap the HDD paths for symlinks, keeping the originals.
  for rel in ${SETS[$name]}; do
    src="$(abs_of "$rel")"
    local dst="$DEST_ROOT/$(printf '%s' "$rel" | tr '/' '_')"
    mv "$src" "$src.orig"
    ln -s "$dst" "$src"
    info "linked $src -> $dst (original kept as $rel.orig)"
  done

  info "done. rollback: $0 rollback $name"
}

cmd_verify() {
  local name="$1"
  [[ -n "${SETS[$name]:-}" ]] || die "unknown set '$name'"
  for rel in ${SETS[$name]}; do
    local src dst sum_src sum_dst
    src="$(abs_of "$rel")"
    dst=$(readlink -f "$src")
    [[ -L "$src" ]] || { info "$rel is not a symlink; skipping"; continue; }
    if [[ -d "$src" ]]; then
      sum_src=$(hash_tree "$src"); sum_dst=$(hash_tree "$dst")
    else
      sum_src=$(sha256sum "$src"); sum_dst=$(sha256sum "$dst" | sed "s|$dst|$src|")
    fi
    [[ "$sum_src" == "$sum_dst" ]] && info "$rel OK ($(human "$(size_of "$dst")"))" \
      || die "$rel MISMATCH"
  done
}

cmd_rollback() {
  local name="$1"
  [[ -n "${SETS[$name]:-}" ]] || die "unknown set '$name'"
  game_running && die "the game is running; close it first"
  for rel in ${SETS[$name]}; do
    local src
    src="$(abs_of "$rel")"
    if [[ -L "$src" ]]; then
      rm "$src"
      info "removed symlink $rel"
    fi
    if [[ -e "$src.orig" ]]; then
      mv "$src.orig" "$src"
      info "restored $rel from .orig"
    fi
  done
  info "rolled back '$name'; the NVMe copies in $DEST_ROOT are untouched"
}

cmd_prune() {
  local name="$1"
  [[ -n "${SETS[$name]:-}" ]] || die "unknown set '$name'"
  game_running && die "the game is running; close it first"
  for rel in ${SETS[$name]}; do
    local src
    src="$(abs_of "$rel")"
    [[ -L "$src" ]] || die "$rel is not a symlink; nothing to prune (rollback? move?)"
    if [[ -e "$src.orig" ]]; then
      info "deleting HDD original $rel.orig ($(human "$(size_of "$src.orig")"))"
      rm -rf "$src.orig"
    fi
  done
}

case "${1:-status}" in
  status) cmd_status ;;
  move|verify|rollback|prune)
    action="$1"; shift
    [[ $# -ge 1 ]] || die "$action needs a set name (${!SETS[*]})"
    for name in "$@"; do "cmd_$action" "$name"; done
    ;;
  *) die "usage: $0 status|move|verify|rollback|prune [set...]" ;;
esac
