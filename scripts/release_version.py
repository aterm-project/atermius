#!/usr/bin/env python3
"""Keep product versions in sync. Never change protocol or dependency versions."""
import argparse
from datetime import datetime
from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[1]
STAMP = re.compile(r"([0-9]{8})\.([1-9][0-9]{0,3})")
TAG = re.compile(r"(?:^|-)([0-9]{8}\.[0-9]{1,4})(?:-[a-f0-9]{7,40})?$")


def native_version(stamp):
    match = STAMP.fullmatch(stamp)
    if not match:
        raise ValueError("expected YYYYMMDD.N")
    day, sequence = match.groups()
    datetime.strptime(day, "%Y%m%d")
    # Cargo/pub require three components. Windows resources use 16-bit fields.
    return f"{day[:4]}.{int(day[4:])}.{sequence}"


def release_version(tag=""):
    match = TAG.search(tag)
    stamp = match[1] if match else (ROOT / "VERSION").read_text().strip()
    native_version(stamp)
    return stamp


def version_files(stamp):
    native = native_version(stamp)
    edits = {ROOT / "VERSION": stamp + "\n"}

    def replace(path, pattern, value, count=1):
        path = ROOT / path
        source = edits[path] if path in edits else path.read_text()
        updated, found = re.subn(pattern, lambda m: m[1] + value, source, flags=re.M)
        if found != count:
            raise ValueError(f"{path}: expected {count} version fields, found {found}")
        edits[path] = updated

    replace("apps/client/pubspec.yaml", r"^(version: )[0-9.]+(?=\+)", native)
    replace("apps/client/lib/app_update/release_tag.dart",
            r"^(const sourceVersion = ')[0-9.]+", stamp)
    replace("tools/atermius-mcp-linux/main.go", r'^(var version = ")[0-9.]+', stamp)
    replace("workspace-agent/admin-protocol/src/lib.rs",
            r'^(pub const APP_VERSION: &str = ")[0-9.]+', stamp)
    for directory in ("server", "workspace-agent", "workspace-agent/admin-protocol"):
        replace(f"{directory}/Cargo.toml", r'^(version = ")[0-9.]+', native)
    for directory in ("server", "workspace-agent"):
        replace(f"{directory}/Cargo.lock",
                r'^(name = "atermius-(?:agent|server|workspace-admin)"\nversion = ")[0-9.]+',
                native, 2)
    for directory in ("site", "integration/web"):
        for filename in ("package.json", "package-lock.json"):
            replace(f"{directory}/{filename}", r'^(  "version": ")[0-9.]+', native)
        replace(f"{directory}/package-lock.json",
                r'^(    "": \{\n      "name": "atermius-[^"]+",\n      "version": ")[0-9.]+', native)
    return edits


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    group = parser.add_mutually_exclusive_group()
    group.add_argument("--set", dest="stamp", metavar="YYYYMMDD.N")
    group.add_argument("--check", action="store_true")
    group.add_argument("--tag", help="Dated release tag, otherwise use VERSION")
    parser.add_argument("--native", action="store_true")
    args = parser.parse_args()
    stamp = args.stamp or release_version(args.tag or "")
    if args.stamp or args.check:
        changes = {p: data for p, data in version_files(stamp).items()
                   if not p.exists() or p.read_text() != data}
        if args.check and changes:
            parser.error("version mismatch in " + ", ".join(str(p.relative_to(ROOT)) for p in changes))
        for path, data in changes.items():
            path.write_text(data)
    print(native_version(stamp) if args.native else stamp)


if __name__ == "__main__":
    main()
