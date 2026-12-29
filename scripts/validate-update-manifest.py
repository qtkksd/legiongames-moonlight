#!/usr/bin/env python3
"""Validate a Moonlight schema-2 update manifest and its local assets.

Checks schema/channel/version/build fields, both required signatures, asset URL
shape, and optionally SHA-256/size against files under --asset-root and the
signatures against verification keys (private keys are accepted; their public
part is derived).
"""
from __future__ import annotations

import argparse
from pathlib import Path

import update_manifest_lib as lib


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--input", required=True)
    parser.add_argument("--expect-channel", choices=lib.CHANNELS)
    parser.add_argument("--expect-version")
    parser.add_argument("--asset-root", help="directory containing the version assets")
    parser.add_argument("--allow-unsigned", action="store_true",
                        help="validate an unsigned prepared manifest")
    parser.add_argument("--ed25519-key", help="Ed25519 key for signature verification")
    parser.add_argument("--rsa-key", help="RSA key for signature verification")
    args = parser.parse_args()

    manifest = lib.load_manifest(Path(args.input))
    lib.validate_manifest_obj(
        manifest,
        expect_channel=args.expect_channel,
        expect_version=args.expect_version,
        allow_unsigned=args.allow_unsigned,
        asset_root=args.asset_root,
    )
    if bool(args.ed25519_key) != bool(args.rsa_key):
        raise SystemExit("pass both --ed25519-key and --rsa-key or neither")
    if args.ed25519_key and args.rsa_key:
        if args.allow_unsigned:
            raise SystemExit("cannot verify signatures in unsigned mode")
        lib.verify_signatures(manifest, args.ed25519_key, args.rsa_key)
    if args.allow_unsigned:
        print(f"unsigned manifest OK: {args.input}")
    else:
        print(f"manifest OK: {args.input} channel={manifest.get('channel')} "
              f"version={manifest.get('version')} build={manifest.get('build')}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
