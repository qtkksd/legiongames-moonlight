#!/usr/bin/env python3
"""Resolve and validate the target version for a channel rollback.

Supports the staging and production channels.  Only signed schema-2 manifests
with matching asset checksums are accepted.  Signature verification is done
when --ed25519-key/--rsa-key are supplied.  This script only reads /pkgs and
writes metadata; Jenkins performs the atomic latest repoint after approval.
"""
from __future__ import annotations

import argparse
import os
from pathlib import Path

import update_manifest_lib as lib


def version_key(name: str):
    parts = []
    for piece in name.lstrip("v").replace("-", ".").split("."):
        if piece.isdigit():
            parts.append((0, int(piece)))
        else:
            parts.append((1, piece))
    return parts


def read_latest_name(root: Path) -> str:
    latest = root / "latest"
    if not latest.exists() and not latest.is_symlink():
        raise SystemExit(f"latest symlink missing: {latest}")
    name = os.readlink(latest) if latest.is_symlink() else latest.name
    name = os.path.basename(str(name).rstrip("/"))
    if name in ("", ".", "..") or "/" in name:
        raise SystemExit(f"unsafe latest target: {name!r}")
    return name


def validate_candidate(path: Path, expect_channel: str, keys) -> dict:
    manifest = lib.load_manifest(path / "manifest.json")
    lib.validate_manifest_obj(
        manifest,
        expect_channel=expect_channel,
        asset_root=path,
    )
    if keys is not None:
        lib.verify_signatures(manifest, keys[0], keys[1])
    return manifest


def write_properties(path: Path, values: dict) -> None:
    lines = []
    for key, value in values.items():
        text = str(value).replace("\\", "\\\\").replace("\n", "\\n")
        lines.append(f"{key}={text}")
    Path(path).write_text("\n".join(lines) + "\n", encoding="utf-8")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--pkgs-root", default="/pkgs/moonlight")
    parser.add_argument("--channel", required=True, choices=("stg", "prod"))
    parser.add_argument("--version", default="",
                        help="target version (without v); default: previous version")
    parser.add_argument("--ed25519-key")
    parser.add_argument("--rsa-key")
    parser.add_argument("--metadata", required=True)
    args = parser.parse_args()

    if bool(args.ed25519_key) != bool(args.rsa_key):
        raise SystemExit("pass both --ed25519-key and --rsa-key or neither")
    keys = (args.ed25519_key, args.rsa_key) if args.ed25519_key else None

    pkgs_root = Path(args.pkgs_root)
    if args.channel == "stg":
        root = pkgs_root / "stg"
        expect_channel = "staging"
        manifest_channel = "staging"
    else:
        root = pkgs_root
        expect_channel = "stable"
        manifest_channel = "stable"

    current_name = read_latest_name(root)
    current_path = root / current_name
    current_manifest = None
    try:
        current_manifest = validate_candidate(current_path, expect_channel, None)
    except Exception:
        current_manifest = None
    current_build = int(current_manifest["build"]) if current_manifest else None

    if args.version.strip():
        requested = args.version.strip()
        name = requested if requested.startswith("v") else f"v{requested}"
        if "/" in name or name in (".", ".."):
            raise SystemExit(f"invalid version: {requested!r}")
        target_dir = root / name
        if not target_dir.is_dir() or target_dir.is_symlink():
            raise SystemExit(f"rollback target not found: {target_dir}")
        if target_dir.name == current_name:
            raise SystemExit(f"{target_dir.name} is already the latest version")
        target_manifest = validate_candidate(target_dir, expect_channel, keys)
    else:
        candidates = []
        for entry in sorted(root.iterdir(), key=lambda p: version_key(p.name)):
            if not entry.name.startswith("v"):
                continue
            if entry.is_symlink() or not entry.is_dir():
                continue
            if entry.name == current_name:
                continue
            try:
                manifest = validate_candidate(entry, expect_channel, keys)
            except Exception:
                continue
            candidates.append((int(manifest["build"]), version_key(entry.name), entry, manifest))
        if not candidates:
            raise SystemExit("no valid signed schema-2 rollback candidate found")
        lower = [c for c in candidates if current_build is not None and c[0] < current_build]
        pool = lower if lower else candidates
        pool.sort(key=lambda item: (item[0], item[1]))
        _, _, target_dir, target_manifest = pool[-1]

    metadata = {
        "ROLLBACK_CHANNEL": args.channel,
        "ROLLBACK_MANIFEST_CHANNEL": manifest_channel,
        "ROLLBACK_CURRENT": current_name,
        "ROLLBACK_CURRENT_BUILD": current_build if current_build is not None else "",
        "ROLLBACK_VERSION": target_manifest["version"],
        "ROLLBACK_RELEASE_DIR": target_dir.name,
        "ROLLBACK_TARGET_DIR": target_dir,
        "ROLLBACK_BUILD": target_manifest["build"],
        "ROLLBACK_COMMIT": target_manifest["commit"],
        "ROLLBACK_COMMIT_FULL": target_manifest["commit_full"],
    }
    write_properties(Path(args.metadata), metadata)
    print(
        f"rollback candidate channel={args.channel} current={current_name} "
        f"target={target_dir.name} version={target_manifest['version']} "
        f"build={target_manifest['build']}"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
