#!/usr/bin/env python3
"""Build an unsigned Moonlight schema-2 update manifest.

Assets are read from local files and their SHA-256 and size are computed here;
the manifest is then signed by scripts/sign-update-manifest.py.
"""
from __future__ import annotations

import argparse
import time
from pathlib import Path
from urllib.parse import urlparse

import update_manifest_lib as lib


def parse_asset(value: str):
    if "=" not in value:
        raise argparse.ArgumentTypeError("asset must be NAME=PATH")
    name, path = value.split("=", 1)
    if not lib.VERSION_TOKEN_RE.match(name):
        raise argparse.ArgumentTypeError(f"invalid asset name: {name!r}")
    return name, Path(path)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--channel", required=True, choices=lib.CHANNELS)
    parser.add_argument("--version", required=True)
    parser.add_argument("--tag", default="")
    parser.add_argument("--commit", required=True)
    parser.add_argument("--commit-full", required=True)
    parser.add_argument("--build", required=True, type=int)
    parser.add_argument("--min-supported-build", type=int, default=0)
    parser.add_argument("--describe", default="")
    parser.add_argument("--url-base", required=True,
                        help="base asset URL, e.g. https://.../moonlight/stg/latest")
    parser.add_argument("--asset", action="append", type=parse_asset,
                        required=True, help="NAME=PATH (repeatable)")
    parser.add_argument("--output", required=True)
    args = parser.parse_args()

    if not lib.VERSION_TOKEN_RE.match(args.version):
        raise SystemExit(f"invalid version token: {args.version!r}")
    if args.build <= 0:
        raise SystemExit("build must be a positive integer")
    if args.min_supported_build < 0:
        raise SystemExit("min_supported_build must be >= 0")
    if args.min_supported_build > args.build:
        raise SystemExit("min_supported_build cannot be greater than build")
    if not args.commit or not args.commit_full:
        raise SystemExit("commit and commit_full are required")

    parsed_base = urlparse(args.url_base)
    if parsed_base.scheme.lower() != "https" or not parsed_base.netloc:
        raise SystemExit("url-base must be an https URL with a host")

    assets = {}
    for name, path in args.asset:
        if name in assets:
            raise SystemExit(f"duplicate asset name: {name!r}")
        if not path.is_file() or path.stat().st_size <= 0:
            raise SystemExit(f"asset {name!r} is missing or empty: {path}")
        base = args.url_base.rstrip("/")
        url = f"{base}/{name}/{path.name}"
        assets[name] = {
            "url": url,
            "sha256": lib.sha256_file(path),
            "size": path.stat().st_size,
        }

    manifest = {
        "schema": 2,
        "version": args.version,
        "tag": args.tag,
        "commit": args.commit,
        "commit_full": args.commit_full,
        "build": args.build,
        "channel": args.channel,
        "min_supported_build": args.min_supported_build,
        "released_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "assets": assets,
    }
    if args.describe:
        manifest["describe"] = args.describe

    lib.validate_manifest_obj(
        manifest,
        expect_channel=args.channel,
        allow_unsigned=True,
        asset_root=None,
    )
    lib.dump_manifest(manifest, Path(args.output))
    print(f"wrote unsigned manifest: {args.output}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
