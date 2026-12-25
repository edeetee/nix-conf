#!/usr/bin/env bash
# Rewrite the PengVIn non-Steam Steam shortcut so it calls the Nix wrapper
# (/run/current-system/sw/bin/pengvin) instead of the raw installed binary.
# Run it on homeserver-edt with Steam CLOSED - Steam overwrites shortcuts.vdf
# when it exits. Usage:
#   scripts/pengvin-steam-shortcut.sh [--wrapper PATH] [--file SHORTCUTS_VDF] [--dry-run]
#
# Why: the raw binary cannot start outside the wrapper's LD_LIBRARY_PATH. From
# Steam it died before main with
#   pengvin: error while loading shared libraries: libGL.so.1
# (see ~/.local/share/Steam/logs/console-linux.txt), so the shortcut's process
# exited in the same second and nothing ever launched (PENGVIN.md follow-up 3).
#
# Only the Exe string is rewritten. The appid is a field stored in the vdf
# itself, so it does NOT change when Exe is edited - the grid art
# (<appid>*.png) and the icon path stay valid and must not be renamed (doing so
# makes the library background disappear).
set -euo pipefail

wrapper="/run/current-system/sw/bin/pengvin"
file=""
dry_run=0
while [ $# -gt 0 ]; do
  case "$1" in
    --wrapper) wrapper="$2"; shift 2 ;;
    --file)    file="$2"; shift 2 ;;
    --dry-run) dry_run=1; shift ;;
    *) echo "usage: $0 [--wrapper PATH] [--file SHORTCUTS_VDF] [--dry-run]" >&2; exit 2 ;;
  esac
done

if [ -z "$file" ]; then
  file="$(ls "$HOME"/.local/share/Steam/userdata/*/config/shortcuts.vdf 2>/dev/null | head -1 || true)"
fi
if [ -z "$file" ] || [ ! -f "$file" ]; then
  echo "pengvin-steam-shortcut: no Steam shortcuts.vdf found" >&2; exit 1
fi

if [ "$dry_run" = 0 ] && pgrep -f 'steamrt64/steam' >/dev/null 2>&1; then
  echo "pengvin-steam-shortcut: Steam is running - close it first (it rewrites $file on exit)" >&2
  exit 1
fi

command -v node >/dev/null || { echo "pengvin-steam-shortcut: needs node" >&2; exit 1; }

node - "$file" "$wrapper" "$dry_run" <<'EOF'
const fs = require('fs');
const [vdf, wrapper, dryArg] = process.argv.slice(2);
const dry = dryArg === '1';
const buf = fs.readFileSync(vdf);

// binary VDF: \x01<key>\x00<string>\x00 ; strings are NUL-terminated
function field(name) {
  const key = Buffer.from('\x01' + name + '\x00', 'binary');
  const at = buf.indexOf(key);
  if (at < 0) return null;
  const start = at + key.length;
  const end = buf.indexOf(0, start);
  return buf.subarray(start, end).toString('utf8');
}

const rawExe = (field('Exe') || '').replace(/^"|"$/g, '');
if (!rawExe) { console.error('pengvin-steam-shortcut: no Exe field in ' + vdf); process.exit(1); }
if (rawExe === wrapper) { console.log('already points at ' + wrapper + ' - nothing to do'); process.exit(0); }
console.log(`Exe:  ${rawExe}\n  ->  ${wrapper}`);

// rewrite just the Exe value in place
const out = Buffer.from(buf.toString('binary')
  .split('"' + rawExe + '"').join('"' + wrapper + '"'), 'binary');
if (out.indexOf(Buffer.from(wrapper, 'utf8')) < 0) {
  console.error('pengvin-steam-shortcut: could not rewrite Exe'); process.exit(1);
}
if (out.indexOf(Buffer.from('"' + rawExe + '"', 'binary')) >= 0) {
  console.error('pengvin-steam-shortcut: Exe string not found in ' + vdf); process.exit(1);
}
if (dry) { console.log('dry run: nothing written'); process.exit(0); }

fs.writeFileSync(vdf, out);
fs.writeFileSync(vdf + '.bak', buf);
console.log('wrote ' + vdf + ' (backup: ' + vdf + '.bak)');
EOF
