#!/usr/bin/env python3
"""Sign a Moonlight schema-2 update manifest with Ed25519 + RSA-PSS.

The signed bytes are the canonical JSON of the manifest object with the
`signatures` member removed: object keys sorted, arrays preserved, compact
separators, UTF-8. This matches CryptoUtil::canonicalJson in the client.

Private keys can be passed as file paths or read from environment variables:
  MOONLIGHT_ED25519_PRIVATE_KEY
  MOONLIGHT_RSA_PSS_PRIVATE_KEY
Key ids default to MOONLIGHT_ED25519_KEY_ID / MOONLIGHT_RSA_PSS_KEY_ID.
"""
from __future__ import annotations

import argparse
import base64
import json
import os
import subprocess
import sys
import tempfile
from pathlib import Path

try:
    from cryptography.hazmat.primitives import hashes, serialization
    from cryptography.hazmat.primitives.asymmetric import ed25519, padding
except Exception:  # pragma: no cover - fallback to OpenSSL CLI
    hashes = None
    serialization = None
    ed25519 = None
    padding = None


def b64url(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b'=').decode('ascii')


def canonical_bytes(manifest: dict) -> bytes:
    unsigned = dict(manifest)
    unsigned.pop('signatures', None)
    return json.dumps(
        unsigned, sort_keys=True, separators=(',', ':'), ensure_ascii=False,
    ).encode('utf-8')


def load_key_source(value: str | None, env_name: str) -> bytes:
    if value:
        if value.startswith('env:'):
            name = value[4:]
            data = os.environ.get(name)
            if not data:
                raise SystemExit(f'missing environment key {name}')
            return data.encode('utf-8')
        return Path(value).read_bytes()
    data = os.environ.get(env_name)
    if not data:
        raise SystemExit(f'missing key: pass --key or set {env_name}')
    return data.encode('utf-8')


def sign_with_cryptography(private_pem: bytes, message: bytes, kind: str) -> bytes:
    key = serialization.load_pem_private_key(private_pem, password=None)
    if kind == 'ed25519':
        if not isinstance(key, ed25519.Ed25519PrivateKey):
            raise SystemExit('provided key is not an Ed25519 private key')
        return key.sign(message)
    if kind == 'rsa-pss-sha256':
        return key.sign(
            message,
            padding.PSS(
                mgf=padding.MGF1(hashes.SHA256()),
                salt_length=padding.PSS.DIGEST_LENGTH,
            ),
            hashes.SHA256(),
        )
    raise SystemExit(f'unknown key kind: {kind}')


def sign_with_openssl(private_pem: bytes, message: bytes, kind: str) -> bytes:
    with tempfile.TemporaryDirectory() as td:
        key_path = Path(td) / 'key.pem'
        msg_path = Path(td) / 'msg.bin'
        sig_path = Path(td) / 'sig.bin'
        key_path.write_bytes(private_pem)
        os.chmod(key_path, 0o600)
        msg_path.write_bytes(message)
        if kind == 'ed25519':
            cmd = [
                'openssl', 'pkeyutl', '-sign', '-inkey', str(key_path),
                '-rawin', '-in', str(msg_path), '-out', str(sig_path),
            ]
        elif kind == 'rsa-pss-sha256':
            cmd = [
                'openssl', 'dgst', '-sha256', '-sign', str(key_path),
                '-sigopt', 'rsa_padding_mode:pss',
                '-sigopt', 'rsa_pss_saltlen:digest',
                '-out', str(sig_path), str(msg_path),
            ]
        else:
            raise SystemExit(f'unknown key kind: {kind}')
        result = subprocess.run(cmd, capture_output=True, text=True)
        if result.returncode != 0:
            raise SystemExit(f'openssl signing failed: {result.stderr.strip()}')
        return sig_path.read_bytes()


def sign(private_pem: bytes, message: bytes, kind: str) -> bytes:
    if serialization is not None:
        try:
            return sign_with_cryptography(private_pem, message, kind)
        except Exception as exc:
            print(f'cryptography signing unavailable ({exc}); using openssl',
                  file=sys.stderr)
    return sign_with_openssl(private_pem, message, kind)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--input', required=True, help='unsigned manifest JSON')
    parser.add_argument('--output', required=True, help='signed manifest JSON')
    parser.add_argument('--ed25519-key')
    parser.add_argument('--rsa-key')
    parser.add_argument('--ed25519-key-id',
                        default=os.environ.get('MOONLIGHT_ED25519_KEY_ID', ''))
    parser.add_argument('--rsa-key-id',
                        default=os.environ.get('MOONLIGHT_RSA_PSS_KEY_ID', ''))
    args = parser.parse_args()

    if not args.ed25519_key_id or not args.rsa_key_id:
        raise SystemExit('both --ed25519-key-id and --rsa-key-id are required')

    manifest = json.loads(Path(args.input).read_text(encoding='utf-8'))
    if not isinstance(manifest, dict):
        raise SystemExit('manifest must be a JSON object')
    if str(manifest.get('schema', '')) != '2':
        raise SystemExit('only schema 2 manifests can be signed')
    manifest.pop('signatures', None)

    message = canonical_bytes(manifest)
    ed_key = load_key_source(args.ed25519_key, 'MOONLIGHT_ED25519_PRIVATE_KEY')
    rsa_key = load_key_source(args.rsa_key, 'MOONLIGHT_RSA_PSS_PRIVATE_KEY')
    signatures = [
        {
            'alg': 'ed25519',
            'key_id': args.ed25519_key_id,
            'signature': b64url(sign(ed_key, message, 'ed25519')),
        },
        {
            'alg': 'rsa-pss-sha256',
            'key_id': args.rsa_key_id,
            'signature': b64url(sign(rsa_key, message, 'rsa-pss-sha256')),
        },
    ]
    signed = dict(manifest)
    signed['signatures'] = signatures
    Path(args.output).write_text(
        json.dumps(signed, indent=2, ensure_ascii=False) + '\n',
        encoding='utf-8',
    )
    print(f'wrote signed manifest: {args.output}')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
