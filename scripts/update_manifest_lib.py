#!/usr/bin/env python3
"""Shared helpers for Moonlight schema-2 update manifests.

The signed bytes are the canonical JSON of the manifest object with the
`signatures` member removed: object keys sorted, arrays preserved, compact
separators, UTF-8.  This matches CryptoUtil::canonicalJson in the client and
scripts/sign-update-manifest.py.
"""
from __future__ import annotations

import base64
import hashlib
import json
import os
import re
import subprocess
import tempfile
from pathlib import Path
from urllib.parse import urlparse

CHANNELS = ("staging", "stable")
VERSION_TOKEN_RE = re.compile(r"^[0-9A-Za-z][0-9A-Za-z._+-]*$")
SHA256_RE = re.compile(r"^[0-9a-fA-F]{64}$")
SIGNATURE_ALGS = ("ed25519", "rsa-pss-sha256")


class ManifestError(Exception):
    pass


def b64url_encode(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode("ascii")


def b64url_decode(value: str) -> bytes:
    if not value:
        raise ManifestError("empty base64url value")
    padded = value.encode("ascii")
    padded += b"=" * (-len(padded) % 4)
    try:
        return base64.urlsafe_b64decode(padded)
    except Exception as exc:
        raise ManifestError(f"invalid base64url value: {exc}") from exc


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def canonical_bytes(manifest: dict) -> bytes:
    unsigned = dict(manifest)
    unsigned.pop("signatures", None)
    return json.dumps(
        unsigned, sort_keys=True, separators=(",", ":"), ensure_ascii=False
    ).encode("utf-8")


def load_manifest(path: Path) -> dict:
    try:
        data = json.loads(Path(path).read_text(encoding="utf-8"))
    except Exception as exc:
        raise ManifestError(f"cannot parse manifest {path}: {exc}") from exc
    if not isinstance(data, dict):
        raise ManifestError("manifest must be a JSON object")
    return data


def dump_manifest(manifest: dict, path: Path) -> None:
    Path(path).parent.mkdir(parents=True, exist_ok=True)
    Path(path).write_text(
        json.dumps(manifest, indent=2, ensure_ascii=False) + "\n",
        encoding="utf-8",
    )


def asset_relpath(url: str, version: str) -> str:
    """Return the asset path relative to the version directory.

    Accepted forms:
      .../moonlight/stg/latest/windows/MoonlightSetup.exe -> windows/MoonlightSetup.exe
      .../moonlight/v6.2.15/windows/MoonlightSetup.exe     -> windows/MoonlightSetup.exe
      .../moonlight/latest/linux/Moonlight-x86_64.AppImage -> linux/Moonlight-x86_64.AppImage
    """
    parsed = urlparse(url)
    if parsed.scheme.lower() != "https" or not parsed.netloc:
        raise ManifestError(f"asset URL must be https with a host: {url!r}")
    parts = [part for part in parsed.path.split("/") if part]
    if "latest" in parts:
        index = len(parts) - 1 - parts[::-1].index("latest")
        rel = parts[index + 1:]
    elif version and f"v{version}" in parts:
        index = parts.index(f"v{version}")
        rel = parts[index + 1:]
    else:
        rel = parts[-2:]
    if len(rel) < 2:
        raise ManifestError(f"cannot derive asset path from URL: {url!r}")
    for part in rel:
        if part in ("", ".", ".."):
            raise ManifestError(f"unsafe asset path in URL: {url!r}")
    return "/".join(rel)


def _is_int(value) -> bool:
    return isinstance(value, int) and not isinstance(value, bool)


def validate_manifest_obj(
    manifest: dict,
    *,
    expect_channel: str | None = None,
    allow_unsigned: bool = False,
    asset_root: Path | str | None = None,
    expect_version: str | None = None,
) -> dict:
    if not isinstance(manifest, dict):
        raise ManifestError("manifest must be a JSON object")

    schema = manifest.get("schema")
    if isinstance(schema, bool) or not isinstance(schema, (int, str)):
        raise ManifestError("manifest schema is missing")
    if str(schema) != "2":
        raise ManifestError(f"unsupported manifest schema: {schema!r}")

    if expect_channel is not None and expect_channel not in CHANNELS:
        raise ManifestError(f"invalid expected channel: {expect_channel!r}")
    channel = manifest.get("channel")
    if not isinstance(channel, str) or channel not in CHANNELS:
        raise ManifestError(f"manifest channel must be one of {CHANNELS}: {channel!r}")
    if expect_channel is not None and channel != expect_channel:
        raise ManifestError(
            f"manifest channel {channel!r} does not match expected {expect_channel!r}"
        )

    disabled = manifest.get("disabled", False)
    if not isinstance(disabled, bool):
        raise ManifestError("manifest disabled field must be boolean")

    if not disabled:
        version = manifest.get("version")
        if not isinstance(version, str) or not version:
            raise ManifestError("manifest version is missing")
        if expect_version is not None and version != expect_version:
            raise ManifestError(
                f"manifest version {version!r} does not match expected {expect_version!r}"
            )

        build = manifest.get("build")
        if not _is_int(build) or build <= 0:
            raise ManifestError(f"manifest build must be a positive integer: {build!r}")
        minimum = manifest.get("min_supported_build")
        if not _is_int(minimum) or minimum < 0:
            raise ManifestError(
                f"manifest min_supported_build must be a non-negative integer: {minimum!r}"
            )
        if minimum > build:
            raise ManifestError("min_supported_build is greater than build")

        commit = manifest.get("commit")
        commit_full = manifest.get("commit_full")
        if not isinstance(commit, str) or not commit:
            raise ManifestError("manifest commit is missing")
        if not isinstance(commit_full, str) or not commit_full:
            raise ManifestError("manifest commit_full is missing")

        assets = manifest.get("assets")
        if not isinstance(assets, dict) or not assets:
            raise ManifestError("manifest assets must be a non-empty object")
        for name, asset in assets.items():
            if not isinstance(name, str) or not name:
                raise ManifestError("asset name must be a non-empty string")
            if not isinstance(asset, dict):
                raise ManifestError(f"asset {name!r} must be an object")
            url = asset.get("url")
            if not isinstance(url, str) or not url:
                raise ManifestError(f"asset {name!r} URL is missing")
            parsed = urlparse(url)
            if parsed.scheme.lower() != "https" or not parsed.netloc:
                raise ManifestError(f"asset {name!r} URL must be https: {url!r}")
            sha = asset.get("sha256")
            if not isinstance(sha, str) or not SHA256_RE.match(sha):
                raise ManifestError(f"asset {name!r} sha256 is invalid")
            size = asset.get("size")
            if not _is_int(size) or size <= 0:
                raise ManifestError(f"asset {name!r} size must be a positive integer")

            if asset_root is not None:
                root = Path(asset_root)
                rel = asset_relpath(url, version)
                local = (root / rel).resolve()
                root_resolved = root.resolve()
                if root_resolved not in local.parents and local != root_resolved:
                    raise ManifestError(f"asset {name!r} escapes asset root")
                if not local.is_file():
                    raise ManifestError(f"asset {name!r} is missing at {local}")
                actual_size = local.stat().st_size
                if actual_size != size:
                    raise ManifestError(
                        f"asset {name!r} size mismatch: manifest {size}, file {actual_size}"
                    )
                actual_sha = sha256_file(local)
                if actual_sha.lower() != sha.lower():
                    raise ManifestError(
                        f"asset {name!r} sha256 mismatch: manifest {sha}, file {actual_sha}"
                    )

    signatures = manifest.get("signatures")
    if allow_unsigned:
        if signatures is not None:
            validate_signature_list(signatures)
        return manifest

    validate_signature_list(signatures)
    return manifest


def validate_signature_list(signatures) -> None:
    if not isinstance(signatures, list) or not signatures:
        raise ManifestError("manifest signatures are missing")
    found = set()
    for entry in signatures:
        if not isinstance(entry, dict):
            raise ManifestError("signature entry must be an object")
        alg = entry.get("alg")
        key_id = entry.get("key_id")
        signature = entry.get("signature")
        if alg not in SIGNATURE_ALGS:
            raise ManifestError(f"unknown signature algorithm: {alg!r}")
        if not isinstance(key_id, str) or not key_id:
            raise ManifestError(f"signature {alg!r} key_id is missing")
        if not isinstance(signature, str) or not signature:
            raise ManifestError(f"signature {alg!r} is missing")
        decoded = b64url_decode(signature)
        if alg == "ed25519" and len(decoded) != 64:
            raise ManifestError("ed25519 signature must be 64 bytes")
        if alg == "rsa-pss-sha256" and len(decoded) < 128:
            raise ManifestError("rsa-pss-sha256 signature is too short")
        found.add(alg)
    missing = [alg for alg in SIGNATURE_ALGS if alg not in found]
    if missing:
        raise ManifestError(f"manifest is missing signatures: {', '.join(missing)}")


def _load_pem_key(path: Path):
    try:
        from cryptography.hazmat.primitives import serialization
    except Exception:
        return None
    data = Path(path).read_bytes()
    loaders = (
        lambda: serialization.load_pem_private_key(data, password=None),
        lambda: serialization.load_pem_public_key(data),
        lambda: serialization.load_der_private_key(data, password=None),
        lambda: serialization.load_der_public_key(data),
    )
    for loader in loaders:
        try:
            key = loader()
            if hasattr(key, "public_key"):
                return key.public_key()
            return key
        except Exception:
            continue
    return None


def verify_signatures(
    manifest: dict, ed_key_path: Path | str, rsa_key_path: Path | str
) -> None:
    """Cryptographically verify the manifest's Ed25519 and RSA-PSS signatures.

    Key files may be private or public PEM/DER keys; the public part is used.
    Raw 32-byte Ed25519 public keys are accepted too.
    """
    try:
        from cryptography.hazmat.primitives import hashes
        from cryptography.hazmat.primitives.asymmetric import ed25519, padding
    except Exception:
        verify_signatures_openssl(manifest, ed_key_path, rsa_key_path)
        return

    message = canonical_bytes(manifest)
    signatures = manifest.get("signatures")
    validate_signature_list(signatures)

    ed_pub = _load_pem_key(Path(ed_key_path))
    if ed_pub is None:
        raw = Path(ed_key_path).read_bytes()
        if len(raw) == 32:
            ed_pub = ed25519.Ed25519PublicKey.from_public_bytes(raw)
    if not isinstance(ed_pub, ed25519.Ed25519PublicKey):
        raise ManifestError("verification key is not an Ed25519 key")

    rsa_pub = _load_pem_key(Path(rsa_key_path))
    if rsa_pub is None:
        raise ManifestError("cannot load RSA verification key")

    ed_ok = False
    rsa_ok = False
    for entry in signatures:
        signature = b64url_decode(entry["signature"])
        try:
            if entry["alg"] == "ed25519":
                ed_pub.verify(signature, message)
                ed_ok = True
            elif entry["alg"] == "rsa-pss-sha256":
                rsa_pub.verify(
                    signature,
                    message,
                    padding.PSS(
                        mgf=padding.MGF1(hashes.SHA256()),
                        salt_length=padding.PSS.DIGEST_LENGTH,
                    ),
                    hashes.SHA256(),
                )
                rsa_ok = True
        except Exception:
            continue
    if not ed_ok or not rsa_ok:
        raise ManifestError("manifest signature verification failed")


def verify_signatures_openssl(
    manifest: dict, ed_key_path: Path | str, rsa_key_path: Path | str
) -> None:
    """OpenSSL CLI fallback for verify_signatures when cryptography is absent."""
    message = canonical_bytes(manifest)
    signatures = manifest.get("signatures")
    validate_signature_list(signatures)
    with tempfile.TemporaryDirectory() as tmp:
        tmpdir = Path(tmp)
        msg_path = tmpdir / "message.bin"
        msg_path.write_bytes(message)
        for alg, key_path in (
            ("ed25519", ed_key_path),
            ("rsa-pss-sha256", rsa_key_path),
        ):
            pubs = []
            for entry in signatures:
                if entry.get("alg") == alg:
                    pubs.append(b64url_decode(entry["signature"]))
            if not pubs:
                raise ManifestError(f"missing {alg} signature")
            key_bytes = Path(key_path).read_bytes()
            key_file = tmpdir / f"{alg}.key"
            key_file.write_bytes(key_bytes)
            os.chmod(key_file, 0o600)
            pub_pem = tmpdir / f"{alg}.pub.pem"
            derive = subprocess.run(
                [
                    "openssl", "pkey", "-in", str(key_file), "-pubout",
                    "-out", str(pub_pem),
                ],
                capture_output=True,
            )
            if derive.returncode != 0:
                # Already a public key: pass it through directly.
                pub_pem = key_file
            ok = False
            for index, signature in enumerate(pubs):
                sig_path = tmpdir / f"{alg}.{index}.sig"
                sig_path.write_bytes(signature)
                if alg == "ed25519":
                    cmd = [
                        "openssl", "pkeyutl", "-verify", "-pubin",
                        "-inkey", str(pub_pem), "-rawin",
                        "-in", str(msg_path), "-sigfile", str(sig_path),
                    ]
                else:
                    cmd = [
                        "openssl", "dgst", "-sha256", "-verify", str(pub_pem),
                        "-sigopt", "rsa_padding_mode:pss",
                        "-sigopt", "rsa_pss_saltlen:digest",
                        "-signature", str(sig_path), str(msg_path),
                    ]
                result = subprocess.run(cmd, capture_output=True)
                if result.returncode == 0:
                    ok = True
                    break
            if not ok:
                raise ManifestError(f"{alg} signature verification failed")
