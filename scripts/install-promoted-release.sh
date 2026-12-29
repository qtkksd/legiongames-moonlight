#!/bin/bash
# Sign/validate/install a promoted Moonlight release after Jenkins approval.
# Assumes scripts/prepare-promoted-manifest.py has written the metadata file and
# prepared assets inside the Jenkins workspace. Production signing keys are
# read from OpenBao into 600 temp files, used, then removed before /pkgs write.
set -euo pipefail
umask 077

METADATA=""
PKGS_ROOT="/pkgs/moonlight"
while [ $# -gt 0 ]; do
  case "$1" in
    --metadata) METADATA="$2"; shift 2 ;;
    --pkgs-root) PKGS_ROOT="$2"; shift 2 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done
if [ -z "$METADATA" ] || [ ! -f "$METADATA" ]; then
  echo "ERROR: promotion metadata file is required" >&2
  exit 2
fi
if [ "${PROMOTE_APPROVED:-false}" != "true" ]; then
  echo "ERROR: promotion requires prior Jenkins input approval" >&2
  exit 1
fi

prop() {
  local key="$1"
  local value
  value=$(grep -m1 "^${key}=" "$METADATA" | cut -d= -f2- || true)
  printf '%s' "$value"
}

ACTION=$(prop PROMOTE_ACTION)
SOURCE_CHANNEL=$(prop PROMOTE_SOURCE_CHANNEL)
SOURCE_MANIFEST=$(prop PROMOTE_SOURCE_MANIFEST)
VERSION=$(prop PROMOTE_VERSION)
RELEASE_DIR=$(prop PROMOTE_RELEASE_DIR)
TARGET_DIR=$(prop PROMOTE_TARGET_DIR)
COMMIT=$(prop PROMOTE_COMMIT)
PREPARED_MANIFEST=$(prop PROMOTE_PREPARED_MANIFEST)
PREPARED_ASSETS=$(prop PROMOTE_PREPARED_ASSETS)

if [ -z "$ACTION" ] || [ -z "$VERSION" ] || [ -z "$RELEASE_DIR" ] || [ -z "$TARGET_DIR" ]; then
  echo "ERROR: incomplete promotion metadata" >&2
  exit 1
fi
case "$TARGET_DIR" in
  "${PKGS_ROOT}"/*) ;;
  *) echo "ERROR: unsafe target dir: ${TARGET_DIR}" >&2; exit 1 ;;
esac
case "$RELEASE_DIR" in
  v*) ;;
  *) echo "ERROR: unsafe release dir: ${RELEASE_DIR}" >&2; exit 1 ;;
esac
if printf '%s' "$RELEASE_DIR" | grep -qE '[^0-9A-Za-z._+-]'; then
  echo "ERROR: unsafe release dir: ${RELEASE_DIR}" >&2
  exit 1
fi

WORK=""
SECRETS=""
STAGE_TMP=""
cleanup() {
  if [ -n "${SECRETS}" ]; then rm -rf "${SECRETS}"; fi
  if [ -n "${WORK}" ]; then rm -rf "${WORK}"; fi
  if [ -n "${STAGE_TMP}" ]; then rm -rf "${STAGE_TMP}"; fi
}
trap cleanup EXIT

WORK=$(mktemp -d "${WORKSPACE:-/tmp}/.promote.XXXXXX")

SECRETS=$(mktemp -d "${WORKSPACE:-/tmp}/.promotekeys.XXXXXX")
chmod 700 "${SECRETS}"
fetch_secret() {
  local field="$1"
  local out="$2"
  bao-get moonlight "$field" > "$out"
  chmod 600 "$out"
  if [ ! -s "$out" ]; then
    echo "ERROR: OpenBao field ${field} is empty or unavailable" >&2
    exit 1
  fi
}
fetch_secret ED25519_PRIVATE_KEY "${SECRETS}/ed25519.pem"
fetch_secret RSA_PSS_PRIVATE_KEY "${SECRETS}/rsa.pem"
fetch_secret ED25519_KEY_ID "${SECRETS}/ed25519.id"
fetch_secret RSA_PSS_KEY_ID "${SECRETS}/rsa.id"
ED_ID=$(tr -d '\r\n' < "${SECRETS}/ed25519.id")
RSA_ID=$(tr -d '\r\n' < "${SECRETS}/rsa.id")
if [ -z "${ED_ID}" ] || [ -z "${RSA_ID}" ]; then
  echo "ERROR: OpenBao key ids are empty" >&2
  exit 1
fi

if [ "$ACTION" = "install" ]; then
  if [ -z "$PREPARED_MANIFEST" ] || [ ! -f "$PREPARED_MANIFEST" ]; then
    echo "ERROR: prepared manifest missing" >&2
    exit 1
  fi
  if [ -z "$PREPARED_ASSETS" ] || [ ! -d "$PREPARED_ASSETS" ]; then
    echo "ERROR: prepared assets missing" >&2
    exit 1
  fi
  python3 scripts/sign-update-manifest.py \
    --input "${PREPARED_MANIFEST}" \
    --output "${WORK}/manifest.signed.json" \
    --ed25519-key "${SECRETS}/ed25519.pem" \
    --rsa-key "${SECRETS}/rsa.pem" \
    --ed25519-key-id "${ED_ID}" \
    --rsa-key-id "${RSA_ID}"

  python3 scripts/validate-update-manifest.py \
    --input "${WORK}/manifest.signed.json" \
    --expect-channel stable \
    --expect-version "${VERSION}" \
    --asset-root "${PREPARED_ASSETS}" \
    --ed25519-key "${SECRETS}/ed25519.pem" \
    --rsa-key "${SECRETS}/rsa.pem"

  rm -rf "${SECRETS}"
  SECRETS=""

  if [ -e "${TARGET_DIR}" ] || [ -L "${TARGET_DIR}" ]; then
    echo "ERROR: production version already exists: ${TARGET_DIR}; refusing to overwrite" >&2
    exit 1
  fi
  CHANNEL_ROOT="${PKGS_ROOT}"
  mkdir -p "${CHANNEL_ROOT}"
  STAGE_TMP=$(mktemp -d "${CHANNEL_ROOT}/.tmp-${RELEASE_DIR}.XXXXXX")
  cp -a "${PREPARED_ASSETS}/." "${STAGE_TMP}/"
  cp "${WORK}/manifest.signed.json" "${STAGE_TMP}/manifest.json"
  printf '%s\n' "${COMMIT}" > "${STAGE_TMP}/version"
  chmod -R a+rX "${STAGE_TMP}"

  python3 scripts/validate-update-manifest.py \
    --input "${STAGE_TMP}/manifest.json" \
    --expect-channel stable \
    --expect-version "${VERSION}" \
    --asset-root "${STAGE_TMP}"

  mv -T "${STAGE_TMP}" "${TARGET_DIR}"
  STAGE_TMP=""
elif [ "$ACTION" = "repoint" ]; then
  if [ ! -f "${TARGET_DIR}/manifest.json" ]; then
    echo "ERROR: production manifest missing: ${TARGET_DIR}/manifest.json" >&2
    exit 1
  fi
  python3 scripts/validate-update-manifest.py \
    --input "${TARGET_DIR}/manifest.json" \
    --expect-channel stable \
    --expect-version "${VERSION}" \
    --asset-root "${TARGET_DIR}" \
    --ed25519-key "${SECRETS}/ed25519.pem" \
    --rsa-key "${SECRETS}/rsa.pem"
  rm -rf "${SECRETS}"
  SECRETS=""
else
  echo "ERROR: unknown promotion action: ${ACTION}" >&2
  exit 1
fi

CHANNEL_ROOT="${PKGS_ROOT}"
LINK_TMP="${CHANNEL_ROOT}/.latest.${BUILD_NUMBER:-$$}.$$"
ln -sfn "${RELEASE_DIR}" "${LINK_TMP}"
mv -Tf "${LINK_TMP}" "${CHANNEL_ROOT}/latest"
echo "Promoted ${SOURCE_CHANNEL} version=${VERSION} build=$(prop PROMOTE_BUILD) to stable; latest -> ${RELEASE_DIR}"
