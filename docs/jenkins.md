# Jenkins pipelines (Moonlight stg + prod)

Local Jenkins builds and publishes the Windows installer and Linux x86_64/arm64 AppImages to
`/pkgs/moonlight` on the controller. Source stays in Git; builds and tests run
locally on the controller (Docker `moonlight-build:22.04`), on the `arm64` Pi
agent (Docker `moonlight-build:22.04-arm64`) and VM400 (`windows-msys2`). Update manifests are always signed schema-2 manifests
(Ed25519 + RSA-PSS SHA-256) — there is no unsigned or schema-less output.

## Jobs

| Job | Branch | Pipeline | Purpose |
| --- | --- | --- | --- |
| `moonlight-stg` | `feat/prod-47-stg` | `Jenkinsfile` | Build and publish the staging channel (`/pkgs/moonlight/stg`) |
| `moonlight-prod` | `feat/prod-47-app` | `Jenkinsfile` | Build and publish the production stable channel (`/pkgs/moonlight`) after approval |
| `moonlight-release` | `feat/prod-47-app` | `Jenkinsfile.release` | Promote the current/tagged staging version to production stable after approval |
| `moonlight-promote` | `feat/prod-47-app` | `Jenkinsfile.promote` | Promote a staging version to stable, or re-select an existing production version as latest, after approval |
| `moonlight-rollback` | `feat/prod-47-app` | `Jenkinsfile.rollback` | Validate a previous signed version and atomically repoint `latest` after approval |

All pipeline files use `checkout scm`, so each job checks out the branch
configured in Jenkins itself; no hardcoded branch or repository URL is used.
The Windows stage builds MSVC2022 + Qt6 x64 on the `windows-msys2` agent, the
Linux x86_64 AppImage stage builds in `moonlight-build:22.04` on the controller,
and the Linux arm64 AppImage stage builds in `moonlight-build:22.04-arm64` on
the `arm64` agent. Windows, Linux x86_64 and Linux arm64 are built by these
pipelines; manifests publish assets `windows`, `linux` and `linux_arm64`.

## `Jenkinsfile` parameters

- `CHANNEL` — `auto` (default), `staging`, or `production`. In `auto` mode the
  channel is inferred from `JOB_NAME`: `-stg` -> staging, `-prod` -> production;
  if the job name has neither, the branch is checked (`stg` -> staging,
  `prod` -> production), falling back to staging.
- `VERSION` — release version without the leading `v`.
  - Production: either the commit must be tagged `vX.Y.Z`, or `VERSION` must be
    an explicit `X.Y.Z`. If both are present they must agree. Publishing from
    an untagged/unversioned commit is rejected.
  - Staging: defaults to the exact tag (for `v6.2.15-stg` the manifest version
    is `6.2.15` and the directory is `stg/v6.2.15-stg`), otherwise
    `<app/version.txt>-<sha7>-b<build>`.
- `MIN_SUPPORTED_BUILD` — integer, default `0`; written to the manifest's
  `min_supported_build` and must not exceed `BUILD_NUMBER` (`build` is
  `currentBuild.number`).
- `DRY_RUN` — when true, builds/tests run and the unsigned manifest is
  generated and schema/asset-validated in the workspace, but no OpenBao keys
  are read and `/pkgs` is not touched. Production approval is also skipped.

## Build and test stages

1. **Prepare** (controller) — `checkout scm`, resolves channel/version/tag,
   validates parameters.
2. **Test manifest tooling** (controller) — `py_compile` of all manifest
   scripts and `scripts/test-update-manifest-tools.py`, which generates
   throwaway Ed25519 + RSA-3072 keys, signs schema-2 staging/stable manifests,
   verifies them cryptographically and checks tamper rejection.
3. **Windows (MSVC2022 + Qt6 x64)** (`windows-msys2`) — unchanged build script,
   produces `artifacts/windows/MoonlightSetup.exe` (+ portable zip).
4. **Linux AppImage** (controller/Docker) — unchanged `build-appimage.sh`,
   produces `artifacts/linux/Moonlight-x86_64.AppImage`.
5. **Linux AppImage arm64** (`arm64` agent/Docker) — builds
   `artifacts/linux_arm64/Moonlight-arm64.AppImage` in `moonlight-build:22.04-arm64`.
5. **Approve production publish** (production, non-DRY_RUN) — Jenkins `input`
   gate showing version/tag/commit/build/target; aborted/timeout means no
   production path is touched.
6. **Publish** (controller) — validates artifacts, writes/signs manifest,
   verifies the signed manifest and asset checksums against the keys, then
   installs the version directory and atomically replaces `latest`.

### Channels and paths

Staging (`moonlight-stg`):

- Assets + manifest: `/pkgs/moonlight/stg/v<version>/`
- Asset URLs: `https://pkgs.legiongames.ru/moonlight/stg/latest/...`
- Manifest: `schema: 2`, `channel: "staging"`, `min_supported_build`,
  `build: currentBuild.number`, `commit`, `commit_full`, `tag`, `assets`
  (`windows`, `linux`, `linux_arm64` with `url`, `sha256`, `size`).
- Signed with staging keys; `/pkgs/moonlight/stg/latest` is replaced
  atomically (`ln -sfn` + `mv -Tf`).

Production (`moonlight-prod`):

- Assets + manifest: `/pkgs/moonlight/v<version>/`
- Asset URLs: `https://pkgs.legiongames.ru/moonlight/v<version>/...`
  (versioned/immutable, avoiding a `latest` TOCTOU for the payload).
- Manifest: `schema: 2`, `channel: "stable"`, same metadata fields, production
  keys.
- Existing production version directories are never overwritten; a failed
  validation leaves existing manifests and `latest` unchanged.
- `/pkgs/moonlight/latest` is replaced atomically only after validation and
  approval.

### Signing keys (OpenBao)

Private keys live in OpenBao and are never written to logs or the workspace:

- Production: mount `prod`, path `moonlight` (`bao-get moonlight <FIELD>`).
- Staging: mount `stg`, path `moonlight`
  (`OPENBAO_MOUNT_POINT=stg bao-get moonlight <FIELD>`).

Fields: `ED25519_PRIVATE_KEY`, `RSA_PSS_PRIVATE_KEY`, `ED25519_KEY_ID`,
`RSA_PSS_KEY_ID`. The pipeline writes keys only to `chmod 600` files under a
`700` temporary directory, signs with `scripts/sign-update-manifest.py`,
validates with `scripts/validate-update-manifest.py` (schema, channel,
checksums and both signatures), then deletes the key directory before touching
`/pkgs`. A trap also removes temporary directories on failure.

## Release / promotion jobs

### `Jenkinsfile.release` (production release)

Promotes the current staging `latest` (or `VERSION=...`) to production stable:

1. Validates the staged schema-2 manifest, asset checksums and its staging
   signature (staging keys from OpenBao, temporary files only), checks the
   staged version is `X.Y.Z`, and refuses to overwrite an existing
   `/pkgs/moonlight/v<version>`.
2. Copies assets to `/pkgs/moonlight/v<version>`, rewrites asset URLs to the
   immutable `/moonlight/v<version>/...` paths, and creates a new stable
   schema-2 manifest inheriting commit/build metadata (or overriding
   `MIN_SUPPORTED_BUILD`).
3. Requires Jenkins `input` approval.
4. Signs with production keys, validates signatures/checksums, installs the
   new version directory atomically, then atomically points
   `/pkgs/moonlight/latest` at it. It refuses if `DRY_RUN=true` skips all
   writes.

### `Jenkinsfile.promote`

Same promotion flow with `SOURCE_CHANNEL=stg|prod`:

- `stg` — promote a staged version (current staging `latest` or `VERSION`) to
  production stable as above.
- `prod` — revalidate an existing production version and, after approval,
  atomically repoint production `latest` to it (useful to re-select a
  previously published signed version).

Both jobs always require approval (except `DRY_RUN`) and validate again after
approval before writing.

### `Jenkinsfile.rollback`

Parameters: `CHANNEL=prod|stg`, optional `VERSION`, `DRY_RUN`.

1. Resolves the target: `VERSION` (without `v`) or, if blank, the previous
   valid signed schema-2 version with a lower `build` in that channel.
2. Validates the manifest schema/channel, asset SHA-256/size against the
   version directory, and both Ed25519 + RSA-PSS signatures using the channel's
   OpenBao keys (staging mount via `OPENBAO_MOUNT_POINT=stg`, production mount
   otherwise). Unsigned/schema-1 or checksum-mismatched versions are rejected.
3. Jenkins `input` approval shows current -> target version/build/commit.
4. Re-validates the target immediately before the switch, then atomically
   replaces `latest` with a temporary symlink + `mv -Tf`. Version directories
   and manifests are never modified, so previous manifests are preserved.

## Manifest helper scripts

- `scripts/prepare-update-manifest.py` — builds unsigned schema-2 manifest with
  SHA-256/size from local assets and checks `build >= min_supported_build`.
- `scripts/sign-update-manifest.py` — existing Ed25519 + RSA-PSS signer over
  canonical JSON (keys as files or env vars).
- `scripts/validate-update-manifest.py` — validates schema/channel/fields,
  both signatures, HTTPS asset URLs, and checks SHA-256/size against
  `--asset-root`; can verify signatures against key files.
- `scripts/prepare-promoted-manifest.py` — prepares a staged->stable promotion
  (checksums + unsigned stable manifest with immutable URLs) or validates an
  existing production version for repoint.
- `scripts/install-promoted-release.sh` — post-approval signing, validation,
  atomic install and `latest` switch for promotions.
- `scripts/rollback-target.py` — resolves/validates rollback target (schema-2
  signed manifest only) without modifying `/pkgs`.
- `scripts/test-update-manifest-tools.py` — real sign/verify/tamper self-test
  run in the pipeline.

## Local checks

```bash
python3 -m py_compile scripts/*.py
python3 scripts/test-update-manifest-tools.py
bash -n scripts/install-promoted-release.sh
```
