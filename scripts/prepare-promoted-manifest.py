#!/usr/bin/env python3
"""Prepare a promotion from a staged channel version to production stable.

Source can be the staging channel (`stg`, /pkgs/moonlight/stg/v<version>) or an
existing production version (`prod`, /pkgs/moonlight/v<version>).

For stg sources this validates the staged schema-2 manifest and checksums,
copies the assets into --output-dir/assets and writes an unsigned stable
schema-2 manifest whose asset URLs point to the immutable
/moonlight/v<version>/... paths.  The caller signs it with production keys
after approval.

For prod sources it validates the existing stable schema-2 manifest and emits
metadata for atomically repointing latest after approval.
"""
from __future__ import annotations

import argparse
import os
import re
import shutil
import time
from pathlib import Path

import update_manifest_lib as lib

SEMVER_RE = re.compile(r"^[0-9]+\.[0-9]+\.[0-9]+$")


def read_latest_name(root: Path) -> str:
    latest = root / "latest"
    if not latest.exists() and not latest.is_symlink():
        raise SystemExit(f"latest symlink missing: {latest}")
    if latest.is_symlink():
        name = os.readlink(latest)
    else:
        name = latest.name
    name = os.path.basename(str(name).rstrip("/"))
    if not lib.VERSION_TOKEN_RE.match(name.lstrip("v")) or "/" in name:
        raise SystemExit(f"unsafe latest target: {name!r}")
    return name


def resolve_dir(root: Path, version: str | None, label: str) -> Path:
    if not version:
        return root / read_latest_name(root)
    name = version if version.startswith("v") else f"v{version}"
    if not lib.VERSION_TOKEN_RE.match(name.lstrip("v")):
        raise SystemExit(f"invalid version: {version!r}")
    path = root / name
    if not path.is_dir():
        raise SystemExit(f"{label} version directory not found: {path}")
    return path


def write_properties(path: Path, values: dict) -> None:
    lines = []
    for key, value in values.items():
        text = str(value).replace("\\", "\\\\").replace("\n", "\\n")
        lines.append(f"{key}={text}")
    Path(path).write_text("\n".join(lines) + "\n", encoding="utf-8")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--pkgs-root", default="/pkgs/moonlight")
    parser.add_argument("--source-channel", required=True, choices=("stg", "prod"))
    parser.add_argument("--version", default="",
                        help="source version (without v); defaults to channel latest")
    parser.add_argument("--min-supported-build", type=int, default=None,
                        help="override min_supported_build (default: inherit source)")
    parser.add_argument("--public-base-url",
                        default="https://pkgs.legiongames.ru")
    parser.add_argument("--output-dir", required=True,
                        help="workspace directory for prepared unsigned manifest/assets")
    parser.add_argument("--metadata", required=True,
                        help="properties file describing the prepared promotion")
    args = parser.parse_args()

    pkgs_root = Path(args.pkgs_root)
    output_dir = Path(args.output_dir)
    public_base = args.public_base_url.rstrip("/")
    version_arg = args.version.strip()

    if args.source_channel == "stg":
        source_root = pkgs_root / "stg"
        source_dir = resolve_dir(source_root, version_arg, "staging")
        source_manifest = lib.load_manifest(source_dir / "manifest.json")
        lib.validate_manifest_obj(
            source_manifest,
            expect_channel="staging",
            asset_root=source_dir,
        )
        stable_version = source_manifest.get("version", "")
        if not isinstance(stable_version, str) or not SEMVER_RE.match(stable_version):
            raise SystemExit(
                f"staged manifest version {stable_version!r} is not X.Y.Z; "
                "publish a tagged staging build before promotion"
            )
        release_dir = f"v{stable_version}"
        target_dir = pkgs_root / release_dir
        if target_dir.exists() or target_dir.is_symlink():
            raise SystemExit(
                f"stable version already exists: {target_dir}; refusing to overwrite"
            )
        build = int(source_manifest["build"])
        minimum = (
            int(args.min_supported_build)
            if args.min_supported_build is not None
            else int(source_manifest.get("min_supported_build", 0))
        )
        if minimum > build:
            raise SystemExit("min_supported_build cannot be greater than build")

        assets_dir = output_dir / "assets"
        if assets_dir.exists():
            shutil.rmtree(assets_dir)
        assets_dir.mkdir(parents=True)

        assets = {}
        for name, entry in source_manifest["assets"].items():
            rel = lib.asset_relpath(entry["url"], stable_version)
            src = source_dir / rel
            if not src.is_file():
                raise SystemExit(f"source asset missing: {src}")
            dest = assets_dir / rel
            dest.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(src, dest)
            sha = lib.sha256_file(dest)
            size = dest.stat().st_size
            if sha.lower() != entry["sha256"].lower() or size != entry["size"]:
                raise SystemExit(f"source asset changed during copy: {name}")
            assets[name] = {
                "url": f"{public_base}/moonlight/{release_dir}/{rel}",
                "sha256": sha,
                "size": size,
            }

        manifest = {
            "schema": 2,
            "version": stable_version,
            "tag": f"v{stable_version}",
            "commit": source_manifest["commit"],
            "commit_full": source_manifest["commit_full"],
            "build": build,
            "channel": "stable",
            "min_supported_build": minimum,
            "released_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
            "assets": assets,
        }
        if source_manifest.get("describe"):
            manifest["describe"] = source_manifest["describe"]
        lib.validate_manifest_obj(
            manifest,
            expect_channel="stable",
            allow_unsigned=True,
            asset_root=assets_dir,
        )
        unsigned = output_dir / "manifest.unsigned.json"
        lib.dump_manifest(manifest, unsigned)
        action = "install"
        prepared_manifest = str(unsigned)
        prepared_assets = str(assets_dir)
    else:
        source_root = pkgs_root
        source_dir = resolve_dir(source_root, version_arg, "production")
        source_manifest = lib.load_manifest(source_dir / "manifest.json")
        lib.validate_manifest_obj(
            source_manifest,
            expect_channel="stable",
            asset_root=source_dir,
        )
        stable_version = source_manifest.get("version", "")
        if not isinstance(stable_version, str) or not SEMVER_RE.match(stable_version):
            raise SystemExit(f"production manifest version {stable_version!r} is not X.Y.Z")
        release_dir = source_dir.name
        target_dir = source_dir
        build = int(source_manifest["build"])
        minimum = (
            int(args.min_supported_build)
            if args.min_supported_build is not None
            else int(source_manifest.get("min_supported_build", 0))
        )
        action = "repoint"
        prepared_manifest = ""
        prepared_assets = ""
        latest_name = read_latest_name(source_root)
        if latest_name == release_dir:
            raise SystemExit(f"{release_dir} is already the production latest version")

    metadata = {
        "PROMOTE_ACTION": action,
        "PROMOTE_SOURCE_CHANNEL": args.source_channel,
        "PROMOTE_SOURCE_DIR": source_dir,
        "PROMOTE_SOURCE_MANIFEST": source_dir / "manifest.json",
        "PROMOTE_VERSION": stable_version,
        "PROMOTE_RELEASE_DIR": release_dir,
        "PROMOTE_TARGET_DIR": target_dir,
        "PROMOTE_BUILD": build,
        "PROMOTE_COMMIT": source_manifest["commit"],
        "PROMOTE_COMMIT_FULL": source_manifest["commit_full"],
        "PROMOTE_MIN_SUPPORTED_BUILD": minimum,
        "PROMOTE_PREPARED_MANIFEST": prepared_manifest,
        "PROMOTE_PREPARED_ASSETS": prepared_assets,
    }
    write_properties(Path(args.metadata), metadata)
    print(
        f"prepared promotion source={args.source_channel} version={stable_version} "
        f"build={build} action={action} target={target_dir}"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
