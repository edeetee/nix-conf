#!/usr/bin/env bash
# Keep PengVIn's out-of-closure Nix store dependencies from being collected.
#
# Run on the server as edeetee (no root needed):
#   ./scripts/pengvin-gcroot.sh
#
# PengVIn is built with `nix develop` in ~/dev/PengVIn, whose nixpkgs pin is
# newer than this host's (glibc 2.44 vs 2.42). Its installed binary's ELF
# interpreter and the patched RADV in /mnt/hdd/games/pengvin/deps/mesa-inst
# carry absolute store paths that are NOT in the system closure, so
# nix.gc.automatic deletes them: on 2026-12-23 the boot-time nix-gc removed 6514
# paths and `pengvin` then died at exec ("cannot execute: required file not
# found") with the RADV driver needing a gone libdrm_amdgpu.so.1.
#
# This registers every such path as a GC root (fetching it back from the binary
# cache if it is already gone). Re-run it after `pengvin setup` or a rebuild, or
# whenever `pengvin run --dry-run` / `pengvin setup --dry-run` mentions a missing
# library. The Nix wrapper in pengvin.nix does the interpreter part itself on
# every launch; this script covers the driver's RPATHs as well.
set -euo pipefail

gcroot_base=/nix/var/nix/gcroots/per-user/$USER/pengvin
installed="$HOME/.local/share/PengVIn/current/pengvin"
# Roots are scoped to the installed build (`versions/<id>`) and every other
# build's roots are dropped below, so `pengvin install` (which keeps old
# versions around) cannot make the root set grow without bound.
version=$(basename "$(readlink -f "$HOME/.local/share/PengVIn/current" 2>/dev/null || echo unknown)")
gcroot="$gcroot_base/$version"
patchelf=$(command -v patchelf || ls -d /nix/store/*-patchelf-*/bin/patchelf 2>/dev/null | head -1 || true)
[ -n "$patchelf" ] || { echo "pengvin-gcroot: patchelf not found (nix shell nixpkgs#patchelf)" >&2; exit 1; }
mkdir -p "$gcroot"

root_one() { # $1 = /nix/store/....-name[/lib]
  local sp=${1%/lib} root
  root="$gcroot/$(basename "$sp")"
  if nix-store --add-root "$root" -r "$sp" >/dev/null; then
    echo "ok   $(basename "$sp")"
  else
    echo "FAIL $(basename "$sp"): rebuild PengVIn (see hosts/homeserver-edt/PENGVIN.md)" >&2
    return 1
  fi
}

failed=0

installed="$HOME/.local/share/PengVIn/current/pengvin"
installed="$HOME/.local/share/PengVIn/current/pengvin"
if [ -x "$installed" ]; then
  interp=$("$patchelf" --print-interpreter "$installed")
  root_one "${interp%/lib/*}" || failed=1
fi

deps=/mnt/hdd/games/pengvin/deps
if [ -d "$deps" ]; then
  while read -r p; do
    [ -n "$p" ] && { root_one "$p" || failed=1; }
  done < <(
    # not everything named *.so* is an ELF (mesa's build tree has .so.p stubs)
    find "$deps" -type f \( -name '*.so' -o -name '*.so.*' \) 2>/dev/null |
      while read -r f; do "$patchelf" --print-rpath "$f" 2>/dev/null || true; done |
      tr ':' '\n' | sort -u | grep '^/nix/store/'
  )
fi

exit_status="$failed"

# Drop the roots of every build that is not the installed one (and the legacy
# flat `pengvin-*` roots from before this was version-scoped).
find "$gcroot_base" -mindepth 1 -maxdepth 1 -type d ! -name "$version" -exec rm -rf {} + 2>/dev/null || true
rm -rf "/nix/var/nix/gcroots/per-user/$USER"/pengvin-* 2>/dev/null || true

exit "$exit_status"
