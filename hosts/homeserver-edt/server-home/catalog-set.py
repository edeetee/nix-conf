#!/usr/bin/env python3
"""Set name/icon/description/group metadata for a service on the server home page.

The page (port 80) discovers HTTP services automatically; this only edits the
catalog overlay read live from hosts/homeserver-edt/server-home/catalog.json.
"""

import argparse
import json
import os
import sys
import tempfile

DEFAULT_CATALOG = "/home/edeetee/dev/nix-conf/hosts/homeserver-edt/server-home/catalog.json"
FIELDS = ("name", "icon", "description", "group", "path", "url")


def catalog_path() -> str:
    env = os.environ.get("SERVER_HOME_CATALOG")
    if env:
        return env
    if os.path.exists(DEFAULT_CATALOG):
        return DEFAULT_CATALOG
    return os.path.join(os.path.dirname(os.path.abspath(__file__)), "catalog.json")


def load(path: str) -> dict:
    try:
        with open(path, "r", encoding="utf-8") as f:
            data = json.load(f)
    except FileNotFoundError:
        data = {}
    if not isinstance(data, dict):
        data = {}
    if not isinstance(data.get("services"), dict):
        data["services"] = {}
    return data


def save(path: str, data: dict) -> None:
    directory = os.path.dirname(path) or "."
    os.makedirs(directory, exist_ok=True)
    fd, tmp = tempfile.mkstemp(prefix=".catalog.", suffix=".json", dir=directory)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(data, f, indent=2, ensure_ascii=False)
            f.write("\n")
        os.chmod(tmp, 0o644)
        os.replace(tmp, path)
    finally:
        if os.path.exists(tmp):
            os.unlink(tmp)


def describe(port: str, entry: dict) -> str:
    bits = [f"{port:>5}", entry.get("group", "Services"), entry.get("name", "(auto)")]
    if entry.get("hidden"):
        bits.append("[hidden]")
    line = "  ".join(bits)
    if entry.get("icon"):
        line += f"  {entry['icon']}"
    if entry.get("description"):
        line += f"  - {entry['description']}"
    if entry.get("path"):
        line += f"  (path {entry['path']})"
    return line


def main() -> int:
    p = argparse.ArgumentParser(
        prog="server-home-set",
        description="Add or update an icon, name and context for a service on the server home page.",
        epilog="Examples:\n"
        "  server-home-set --port 8090 --name 'Property Search' --icon 🏠 --description 'House-hunting map' --group Apps\n"
        "  server-home-set --port 8090 --hidden\n"
        "  server-home-set --list",
        formatter_class=argparse.RawDescriptionHelpFormatter,
    )
    p.add_argument("--port", type=int, help="TCP port the service listens on")
    p.add_argument("--name", help="Display name")
    p.add_argument("--icon", help="Emoji or image URL")
    p.add_argument("--description", help="One-line context shown on the card")
    p.add_argument("--group", help="Card group, e.g. Apps, Media, System")
    p.add_argument("--path", help="Page path to open (default /)")
    p.add_argument("--url", help="Full URL override (needed for a loopback-only service)")
    p.add_argument("--hidden", action="store_true", help="Hide this port from the page")
    p.add_argument("--visible", action="store_true", help="Show this port again")
    p.add_argument("--remove", action="store_true", help="Remove this port's catalog entry")
    p.add_argument("--list", action="store_true", help="List catalogued services")
    p.add_argument("--catalog", help="Path to catalog.json (default: repo file)")
    args = p.parse_args()

    path = args.catalog or catalog_path()
    data = load(path)

    if args.list:
        entries = data["services"]
        if not entries:
            print(f"No catalog entries in {path}")
            return 0
        print(f"{len(entries)} catalog entr{'y' if len(entries) == 1 else 'ies'} in {path}")
        for port in sorted(entries, key=lambda x: (int(x) if x.isdigit() else 0)):
            print(describe(port, entries[port]))
        return 0

    if args.port is None:
        p.error("--port is required unless --list is used")
    if not (1 <= args.port <= 65535):
        p.error("--port must be between 1 and 65535")
    port = str(args.port)

    if args.remove:
        if port in data["services"]:
            del data["services"][port]
            save(path, data)
            print(f"Removed port {port} from {path}")
        else:
            print(f"Port {port} is not in {path}")
        return 0

    entry = dict(data["services"].get(port, {}))
    changed = False
    for field in FIELDS:
        value = getattr(args, field)
        if value is not None:
            if value.strip() == "":
                entry.pop(field, None)
            else:
                entry[field] = value.strip()
            changed = True
    if args.hidden:
        entry["hidden"] = True
        changed = True
    if args.visible:
        entry.pop("hidden", None)
        changed = True

    if port not in data["services"] and not changed:
        p.error(f"port {port} has no entry; pass fields such as --name, --icon or --description")
    if changed:
        data["services"][port] = entry
        save(path, data)
        print(f"Saved port {port} in {path}")
    print(describe(port, entry))
    print("Live on the next refresh of http://homeserver-edt.tailb2aa4b.ts.net/ — commit nix-conf to keep it.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
