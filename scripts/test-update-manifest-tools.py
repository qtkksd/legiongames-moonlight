#!/usr/bin/env python3
"""Real self-test for the manifest prepare/sign/validate scripts.

Generates throwaway Ed25519 + RSA-3072 keys, builds staging and stable
schema-2 manifests, signs them with scripts/sign-update-manifest.py, verifies
them with scripts/validate-update-manifest.py and checks that tampering is
rejected.  No secrets or network access are involved.
"""
from __future__ import annotations

import json
import subprocess
import sys
import tempfile
from pathlib import Path

SCRIPT_DIR = Path(__file__).resolve().parent
PREPARE = SCRIPT_DIR / "prepare-update-manifest.py"
SIGN = SCRIPT_DIR / "sign-update-manifest.py"
VALIDATE = SCRIPT_DIR / "validate-update-manifest.py"


def run(*args, expect_ok=True):
    result = subprocess.run(
        [sys.executable, *map(str, args)],
        capture_output=True,
        text=True,
    )
    if expect_ok and result.returncode != 0:
        raise SystemExit(
            f"command failed ({result.returncode}): {' '.join(map(str, args))}\n"
            f"stdout: {result.stdout}\nstderr: {result.stderr}"
        )
    if not expect_ok and result.returncode == 0:
        raise SystemExit(
            f"command unexpectedly succeeded: {' '.join(map(str, args))}\n"
            f"stdout: {result.stdout}"
        )
    return result


def generate_keys(tmp: Path):
    ed = tmp / "ed25519.pem"
    rsa = tmp / "rsa.pem"
    try:
        from cryptography.hazmat.primitives import serialization
        from cryptography.hazmat.primitives.asymmetric import ed25519, rsa as rsa_mod

        ed_key = ed25519.Ed25519PrivateKey.generate()
        ed.write_bytes(
            ed_key.private_bytes(
                serialization.Encoding.PEM,
                serialization.PrivateFormat.PKCS8,
                serialization.NoEncryption(),
            )
        )
        rsa_key = rsa_mod.generate_private_key(public_exponent=65537, key_size=3072)
        rsa.write_bytes(
            rsa_key.private_bytes(
                serialization.Encoding.PEM,
                serialization.PrivateFormat.PKCS8,
                serialization.NoEncryption(),
            )
        )
        return ed, rsa
    except Exception:
        pass
    subprocess.run(
        ["openssl", "genpkey", "-algorithm", "ED25519", "-out", str(ed)],
        check=True,
        capture_output=True,
    )
    subprocess.run(
        [
            "openssl", "genpkey", "-algorithm", "RSA",
            "-pkeyopt", "rsa_keygen_bits:3072", "-out", str(rsa),
        ],
        check=True,
        capture_output=True,
    )
    return ed, rsa


def make_assets(root: Path):
    (root / "windows").mkdir(parents=True, exist_ok=True)
    (root / "linux").mkdir(parents=True, exist_ok=True)
    (root / "linux_arm64").mkdir(parents=True, exist_ok=True)
    (root / "windows" / "MoonlightSetup.exe").write_bytes(b"MZ" + b"w" * 4096)
    (root / "linux" / "Moonlight-x86_64.AppImage").write_bytes(b"ELF" + b"l" * 4096)
    (root / "linux_arm64" / "Moonlight-arm64.AppImage").write_bytes(b"ELF" + b"a" * 4096)
    return (root / "windows" / "MoonlightSetup.exe",
            root / "linux" / "Moonlight-x86_64.AppImage",
            root / "linux_arm64" / "Moonlight-arm64.AppImage")


def sign_manifest(tmp: Path, ed: Path, rsa: Path, unsigned: Path, signed: Path):
    run(
        SIGN,
        "--input", unsigned,
        "--output", signed,
        "--ed25519-key", ed,
        "--rsa-key", rsa,
        "--ed25519-key-id", "test-ed-2026-01",
        "--rsa-key-id", "test-rsa-2026-01",
    )


def main() -> int:
    with tempfile.TemporaryDirectory(prefix="moonlight-manifest-test-") as tmpdir:
        tmp = Path(tmpdir)
        ed, rsa = generate_keys(tmp)
        win, lin, lin_arm64 = make_assets(tmp / "assets")

        for channel, version, url_base, tag in (
            ("staging", "6.2.15", "https://pkgs.legiongames.ru/moonlight/stg/latest", "v6.2.15-stg"),
            ("stable", "6.2.15", "https://pkgs.legiongames.ru/moonlight/v6.2.15", "v6.2.15"),
        ):
            prefix = channel
            unsigned = tmp / f"{prefix}.unsigned.json"
            signed = tmp / f"{prefix}.signed.json"
            run(
                PREPARE,
                "--channel", channel,
                "--version", version,
                "--tag", tag,
                "--commit", "6017391",
                "--commit-full", "6017391d5b726600bb4e7ae096cd2a0e170f837d",
                "--build", "150",
                "--min-supported-build", "0",
                "--describe", "v6.2.15-1-g6017391",
                "--url-base", url_base,
                "--asset", f"windows={win}",
                "--asset", f"linux={lin}",
                "--asset", f"linux_arm64={lin_arm64}",
                "--output", unsigned,
            )
            prepared = json.loads(unsigned.read_text(encoding="utf-8"))
            assert prepared["schema"] == 2
            assert prepared["channel"] == channel
            assert prepared["min_supported_build"] == 0
            assert prepared["build"] == 150
            expected_prefix = url_base + "/"
            for asset in prepared["assets"].values():
                assert asset["url"].startswith(expected_prefix), asset["url"]

            run(
                VALIDATE,
                "--input", unsigned,
                "--expect-channel", channel,
                "--asset-root", tmp / "assets",
                "--allow-unsigned",
            )
            sign_manifest(tmp, ed, rsa, unsigned, signed)
            run(
                VALIDATE,
                "--input", signed,
                "--expect-channel", channel,
                "--expect-version", version,
                "--asset-root", tmp / "assets",
                "--ed25519-key", ed,
                "--rsa-key", rsa,
            )
            if channel == "staging":
                run(
                    VALIDATE,
                    "--input", signed,
                    "--expect-channel", "stable",
                    "--asset-root", tmp / "assets",
                    expect_ok=False,
                )

        # Tampered manifest must fail signature verification.
        signed = tmp / "staging.signed.json"
        tampered = tmp / "tampered.json"
        data = json.loads(signed.read_text(encoding="utf-8"))
        data["build"] = 151
        tampered.write_text(json.dumps(data), encoding="utf-8")
        run(
            VALIDATE,
            "--input", tampered,
            "--expect-channel", "staging",
            "--ed25519-key", ed,
            "--rsa-key", rsa,
            expect_ok=False,
        )

        # Missing RSA signature must fail.
        missing = tmp / "missing.json"
        data = json.loads(signed.read_text(encoding="utf-8"))
        data["signatures"] = [s for s in data["signatures"] if s["alg"] != "rsa-pss-sha256"]
        missing.write_text(json.dumps(data), encoding="utf-8")
        run(
            VALIDATE,
            "--input", missing,
            "--expect-channel", "staging",
            expect_ok=False,
        )

        # Old schema must fail.
        old_schema = tmp / "schema1.json"
        data = json.loads(signed.read_text(encoding="utf-8"))
        data["schema"] = 1
        old_schema.write_text(json.dumps(data), encoding="utf-8")
        run(
            VALIDATE,
            "--input", old_schema,
            "--expect-channel", "staging",
            expect_ok=False,
        )

        # HTTP asset URL must fail.
        http_url = tmp / "http.json"
        data = json.loads(signed.read_text(encoding="utf-8"))
        data["assets"]["windows"]["url"] = "http://pkgs.legiongames.ru/x.exe"
        http_url.write_text(json.dumps(data), encoding="utf-8")
        run(
            VALIDATE,
            "--input", http_url,
            "--expect-channel", "staging",
            expect_ok=False,
        )

        # Changed asset must fail checksum/size validation.
        (win).write_bytes(b"MZ" + b"x" * 4096)
        run(
            VALIDATE,
            "--input", signed,
            "--expect-channel", "staging",
            "--asset-root", tmp / "assets",
            "--ed25519-key", ed,
            "--rsa-key", rsa,
            expect_ok=False,
        )

    print("update manifest tools self-test OK")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
