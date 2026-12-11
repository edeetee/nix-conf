#!/bin/bash
# sd-card-in-qemu.sh -- copy a Raspberry Pi SD card to an image and boot it in QEMU.
#
# Why: a Pi that never appears on the network is otherwise undebuggable -- the kernel,
# init and /boot/extlinux/extlinux.conf all live on the ext4 root, which macOS cannot
# read. QEMU's `raspi3b` machine can run the card's own u-boot, dtb and kernel, so
# "does this card's system reach multi-user?" can be answered on the laptop, with a
# serial console attached.
#
# Subcommands:
#   inspect <device>            read-only: extlinux.conf, fstab, fs state, e2fsck -n
#   image   <device> [out]      copy the card (plain `cat`, sudo) to an image file
#   boot    <image>             boot an image in QEMU, serial log beside it
#   all     <device> [out]      inspect, then image, then boot
#
# Examples:
#   ./scripts/sd-card-in-qemu.sh inspect /dev/disk6
#   ./scripts/sd-card-in-qemu.sh all /dev/disk6            # -> ~/sink-pi-card.img
#   ./scripts/sd-card-in-qemu.sh boot ~/sink-pi-card.img
#
# Notes:
#   * The card/device is only ever *read*. Everything QEMU writes lands in the image.
#   * `cat` (not `dd`) is deliberate: it needs no block-size guessing and the copy is
#     exactly the device. It does mean no progress output and no sparseness -- a 32 GB
#     card costs 32 GB of disk. Set IMG=/path with room for that.
#   * raspi3b emulates CPU/RAM/SD/UART only: no USB, no Ethernet, no WiFi. The MIDI
#     keyboard and wlan0 therefore cannot be exercised here; this answers boot-chain
#     and system-closure questions, not device questions. `sink.service` failing for
#     lack of an audio card is expected inside the VM.
#   * Requires `brew install qemu e2fsprogs` (e2fsprogs is keg-only, found by path).
set -u

QEMU=${QEMU:-/opt/homebrew/opt/qemu/bin/qemu-system-aarch64}
DEBUGFS=${DEBUGFS:-/opt/homebrew/opt/e2fsprogs/sbin/debugfs}
E2FSCK=${E2FSCK:-/opt/homebrew/opt/e2fsprogs/sbin/e2fsck}
DUMPE2FS=${DUMPE2FS:-/opt/homebrew/opt/e2fsprogs/sbin/dumpe2fs}
DEFAULT_IMG=${IMG:-$HOME/sink-pi-card.img}
RAM=${RAM:-1024}
SMP=${SMP:-4}

die() { echo "error: $*" >&2; exit 1; }
need() { [ -x "$1" ] || command -v "$1" >/dev/null || die "missing $1 (brew install qemu e2fsprogs)"; }
is_macos() { [ "$(uname -s)" = Darwin ]; }

# The ext4 partition of a whole-disk node: /dev/disk6 -> /dev/disk6s2 (Linux, second).
# Raw (character) nodes are preferred on macOS: they are unbuffered and much faster.
raw_node() {
  local disk=$1 part
  is_macos || { echo "$disk"; return; }
  part=$(diskutil list "$disk" | awk '/Linux|Linux filesystem/ {print $NF; exit}')
  [ -n "$part" ] || die "no Linux partition found on $disk"
  echo "/dev/r$part"
}

whole_node() {
  local disk=$1
  is_macos || { echo "$disk"; return; }
  case $disk in
    /dev/rdisk*) echo "${disk/rdisk/disk}" ;;
    *) echo "$disk" ;;
  esac
}

# Where the QEMU boot files are: the card's own FAT partition, which macOS mounts on
# insertion and which can also be attached from an image. Returns the mount point.
find_firmware() {
  local d
  for d in /Volumes/*; do
    [ -f "$d/u-boot-rpi3.bin" ] && { echo "$d"; return 0; }
  done
  return 1
}

attach_image() {
  local img=$1
  is_macos || return 1
  hdiutil attach -nobrowse -readonly -imagekey diskimage-class=CRawDiskImage "$img" \
    >/dev/null 2>&1 || return 1
}

detach_image() {
  local img=$1
  is_macos || return 0
  hdiutil detach "$(hdiutil info | awk -v img="$img" '$0 ~ img {found=1} found && /^\/dev\/disk/ {print $1; exit}')" \
    >/dev/null 2>&1 || true
}

cmd_inspect() {
  local disk=${1:?usage: inspect <device>} root out
  need "$DEBUGFS"; need "$E2FSCK"
  [ -e "$disk" ] || die "no such device: $disk"
  root=$(raw_node "$disk")
  out=${INSPECT_OUT:-/tmp/sd-card-inspect.txt}
  # Everything goes to a file as well as the terminal: the user is never asked to copy
  # terminal output anywhere, they hand over a path.
  {
  echo "== $disk -> $root =="
  echo
  echo "== superblock =="
  sudo "$DUMPE2FS" -h "$root" 2>&1 |
    grep -E "Filesystem state|Last mounted|Last checked|Free blocks|Free inodes|Errors behavior" || echo "(unreadable)"
  echo
  echo "== /boot/extlinux/extlinux.conf =="
  sudo "$DEBUGFS" -R "cat /boot/extlinux/extlinux.conf" "$root" 2>&1 || echo "(missing)"
  echo
  echo "== /etc/fstab =="
  sudo "$DEBUGFS" -R "cat /etc/fstab" "$root" 2>&1 || echo "(missing)"
  echo
  echo "== journal =="
  # The newest journal file's mtime is the last time this system was up. That single
  # number is the cheapest answer to "did it ever boot again after <date>?" -- the FAT
  # reports can only tell us when a *report* was written.
  sudo "$DEBUGFS" -R "ls -l /var/log/journal" "$root" 2>&1 || echo "(no /var/log/journal)"
  for d in $(sudo "$DEBUGFS" -R "ls /var/log/journal" "$root" 2>/dev/null | grep -v '^debugfs' | tr ' ' '\n' | grep -E '^[0-9a-f]{32}$'); do
    echo "-- /var/log/journal/$d"
    sudo "$DEBUGFS" -R "ls -l /var/log/journal/$d" "$root" 2>&1 | grep -E 'system@|system\.journal|user-' | head -8
  done
  echo
  echo "== read-only fsck (no changes made) =="
  sudo "$E2FSCK" -fn "$root" 2>&1 | tail -15
  } | tee "$out"
  echo
  echo "report also written to: $out"
}

cmd_image() {
  local disk=${1:?usage: image <device> [out]} out=${2:-$DEFAULT_IMG}
  [ -e "$disk" ] || die "no such device: $disk"
  [ -e "$out" ] && die "$out exists; move it or pick another (IMG=/path)"
  need sudo
  # Unmount the FAT partition first: a mounted volume can be mid-write, and a copy
  # taken behind it may not match what the card holds.
  is_macos && diskutil unmount "$(whole_node "$disk")s1" >/dev/null 2>&1 || true
  echo "copying $disk -> $out (plain cat; no progress, this is the slow part)"
  sudo cat "$disk" > "$out" || { rm -f "$out"; die "copy failed"; }
  echo "wrote $out ($(du -h "$out" | cut -f1))"
}

cmd_boot() {
  local img=${1:-$DEFAULT_IMG} log qemu_kernel qemu_dtb tmpfw="" fw
  [ -f "$img" ] || die "no such image: $img"
  need "$QEMU"
  log="${img%.img}.log"
  : > "$log"

  # u-boot and the dtb come from the image's own FAT partition, so what runs in QEMU
  # is what the card would run. Attach the image, copy the two files out, detach again
  # -- they are only needed at machine reset.
  if fw=$(find_firmware); then
    qemu_kernel=$fw/u-boot-rpi3.bin
    qemu_dtb=$fw/bcm2710-rpi-3-b-plus.dtb
  elif attach_image "$img" && fw=$(find_firmware); then
    tmpfw=$(mktemp -d)
    cp "$fw/u-boot-rpi3.bin" "$fw/bcm2710-rpi-3-b-plus.dtb" "$tmpfw"/
    detach_image "$img"
    qemu_kernel=$tmpfw/u-boot-rpi3.bin
    qemu_dtb=$tmpfw/bcm2710-rpi-3-b-plus.dtb
  else
    die "no readable FAT partition with u-boot-rpi3.bin (insert the card, or pass FW=/path)"
  fi
  [ -n "${FW:-}" ] && { qemu_kernel=$FW/u-boot-rpi3.bin; qemu_dtb=$FW/bcm2710-rpi-3-b-plus.dtb; }

  echo "booting $img as raspi3b (${RAM} MB, ${SMP} cpus) -> $log"
  echo "serial console follows; ^C kills the VM"
  "$QEMU" \
    -M raspi3b -m "$RAM" -smp "$SMP" \
    -kernel "$qemu_kernel" \
    -dtb "$qemu_dtb" \
    -drive "file=$img,format=raw,if=sd,cache=unsafe" \
    -serial "file:$log" -display none -no-reboot -monitor none &
  local pid=$!
  # Follow the serial log until QEMU exits.
  tail -n +1 -f "$log" &
  local tailpid=$!
  trap 'kill $tailpid 2>/dev/null; kill $pid 2>/dev/null' INT TERM
  wait $pid || true
  kill $tailpid 2>/dev/null || true
  echo
  echo "serial log kept at $log"
  echo "look for: 'Reached target Multi-User System', or the last lines before it stopped"
}

case ${1:-} in
  inspect) shift; cmd_inspect "$@" ;;
  image)   shift; cmd_image "$@" ;;
  boot)    shift; cmd_boot "$@" ;;
  all)     shift; cmd_inspect "$@"; cmd_image "$@"; cmd_boot "${2:-$DEFAULT_IMG}" ;;
  ""|-h|--help) sed -n '2,30p' "$0" | sed 's/^# \{0,1\}//' ;;
  *) die "unknown subcommand: $1 (inspect|image|boot|all)" ;;
esac
