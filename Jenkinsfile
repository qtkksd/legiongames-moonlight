pipeline {
  agent none
  options { timestamps(); disableConcurrentBuilds() }
  parameters {
    choice(name: 'CHANNEL', choices: ['auto', 'staging', 'production'],
           description: 'auto = infer from JOB_NAME (-stg/-prod) or branch; explicit overrides inference')
    string(name: 'VERSION', defaultValue: '',
           description: 'Release version without leading v. Production requires a vX.Y.Z tag or this parameter; staging defaults to tag/version or app version + commit + build')
    string(name: 'MIN_SUPPORTED_BUILD', defaultValue: '0',
           description: 'Minimum client build allowed to update (must not exceed BUILD_NUMBER)')
    booleanParam(name: 'DRY_RUN', defaultValue: false,
                 description: 'Build and validate the manifest without fetching keys or touching /pkgs')
  }
  environment {
    PKGS_ROOT = '/pkgs/moonlight'
    PKGS_BASE_URL = 'https://pkgs.legiongames.ru'
  }
  stages {
    stage('Prepare') {
      agent { label 'controller' }
      steps {
        checkout scm
        script {
          env.GIT_SHA = sh(script: 'git rev-parse --short=7 HEAD', returnStdout: true).trim()
          env.GIT_SHA_FULL = sh(script: 'git rev-parse HEAD', returnStdout: true).trim()
          env.GIT_DESCRIBE = sh(script: 'git describe --tags --always 2>/dev/null || true', returnStdout: true).trim()
          def branch = (env.BRANCH_NAME ?: env.GIT_BRANCH ?: sh(script: 'git rev-parse --abbrev-ref HEAD', returnStdout: true).trim())
          env.GIT_BRANCH_NAME = branch

          def tags = sh(script: 'git tag --points-at HEAD 2>/dev/null || true', returnStdout: true).trim().readLines().findAll { it }
          def exactTag = tags.find { it ==~ /^v[0-9]+\.[0-9]+\.[0-9]+(-stg)?$/ } ?: (tags ? tags.sort().reverse()[0] : '')

          def explicit = (params.CHANNEL ?: 'auto').toString().trim().toLowerCase()
          def jobName = (env.JOB_NAME ?: '').toLowerCase()
          def branchLower = branch.toLowerCase()
          def channel
          if (explicit in ['staging', 'stg']) {
            channel = 'staging'
          } else if (explicit in ['production', 'prod']) {
            channel = 'production'
          } else if (explicit == 'auto' || explicit == '') {
            if (jobName.contains('-stg')) {
              channel = 'staging'
            } else if (jobName.contains('-prod')) {
              channel = 'production'
            } else if (branchLower.contains('stg')) {
              channel = 'staging'
            } else if (branchLower.contains('prod')) {
              channel = 'production'
            } else {
              channel = 'staging'
            }
          } else {
            error("Unsupported CHANNEL value: ${params.CHANNEL}")
          }

          def appVersion = sh(script: "tr -d '[:space:]' < app/version.txt 2>/dev/null || echo 0.0.0", returnStdout: true).trim()
          def versionParam = (params.VERSION ?: '').toString().trim()
          def tokenRe = /^[0-9A-Za-z][0-9A-Za-z._+-]*$/
          def semverRe = /^[0-9]+\.[0-9]+\.[0-9]+$/
          def version = ''
          def releaseDir = ''
          def releaseTag = ''

          if (channel == 'production') {
            if (versionParam) {
              if (!(versionParam ==~ semverRe)) {
                error("Production VERSION must be X.Y.Z, got '${versionParam}'")
              }
              if (exactTag && exactTag != "v${versionParam}") {
                error("Commit tag '${exactTag}' does not match VERSION 'v${versionParam}'")
              }
              version = versionParam
              releaseTag = exactTag ?: "v${version}"
            } else if (exactTag ==~ /^v[0-9]+\.[0-9]+\.[0-9]+$/) {
              version = exactTag.substring(1)
              releaseTag = exactTag
            } else {
              error("Production publish requires a commit tagged vX.Y.Z or explicit VERSION parameter")
            }
            releaseDir = "v${version}"
          } else {
            if (versionParam) {
              if (!(versionParam ==~ tokenRe)) {
                error("Invalid staging VERSION '${versionParam}'")
              }
              version = versionParam
              releaseTag = exactTag ?: "v${version}"
              releaseDir = "v${version}"
            } else if (exactTag ==~ /^v[0-9]+\.[0-9]+\.[0-9]+-stg$/) {
              releaseTag = exactTag
              version = exactTag.substring(1).replaceFirst(/-stg$/, '')
              releaseDir = exactTag
            } else if (exactTag ==~ /^v.+$/) {
              def tagged = exactTag.substring(1)
              if (!(tagged ==~ tokenRe)) {
                error("Invalid staging tag '${exactTag}'")
              }
              version = tagged
              releaseTag = exactTag
              releaseDir = exactTag
            } else {
              version = "${appVersion}-${env.GIT_SHA}-b${env.BUILD_NUMBER}"
              if (!(version ==~ tokenRe)) {
                error("Invalid generated staging version '${version}'")
              }
              releaseTag = ''
              releaseDir = "v${version}"
            }
          }

          def minRaw = (params.MIN_SUPPORTED_BUILD ?: '0').toString().trim()
          if (!(minRaw ==~ /^[0-9]+$/)) {
            error("MIN_SUPPORTED_BUILD must be a non-negative integer, got '${minRaw}'")
          }
          def minBuild = minRaw.toInteger()
          def buildNumber = env.BUILD_NUMBER.toInteger()
          if (minBuild > buildNumber) {
            error("MIN_SUPPORTED_BUILD (${minBuild}) cannot exceed BUILD_NUMBER (${buildNumber})")
          }

          env.EFFECTIVE_CHANNEL = channel
          env.RELEASE_VERSION = version
          env.RELEASE_DIR = releaseDir
          env.RELEASE_TAG = releaseTag
          env.MIN_SUPPORTED_BUILD = minBuild.toString()
          env.DRY_RUN_FLAG = params.DRY_RUN ? 'true' : 'false'
          env.PROD_APPROVED = 'false'
          currentBuild.description = "${channel} ${version} (${env.GIT_SHA})"
          echo "Resolved channel=${channel} version=${version} dir=${releaseDir} tag=${releaseTag} commit=${env.GIT_SHA_FULL} build=${env.BUILD_NUMBER} dryRun=${env.DRY_RUN_FLAG}"
        }
      }
    }

    stage('Test manifest tooling') {
      agent { label 'controller' }
      steps {
        checkout scm
        sh '''#!/bin/bash
set -euo pipefail
python3 -m py_compile scripts/update_manifest_lib.py scripts/prepare-update-manifest.py scripts/validate-update-manifest.py scripts/sign-update-manifest.py scripts/prepare-promoted-manifest.py scripts/rollback-target.py scripts/test-update-manifest-tools.py
python3 scripts/test-update-manifest-tools.py
'''
      }
    }

    stage('Windows (MSVC2022 + Qt6 x64)') {
      agent { label 'windows-msys2' }
      steps {
        checkout scm
        writeFile file: 'ci-patch.ps1', text: '''$p='globaldefs.pri'
(Get-Content $p) -replace [regex]::Escape('QMAKE_LFLAGS += -cetcompat'),'# ci' | Set-Content $p -Encoding ascii
$p='scripts/generate-bundle.bat'
(Get-Content $p) -replace [regex]::Escape('if not exist "%BUILD_ROOT%\\build-arm64-%BUILD_CONFIG%\\Moonlight.msi" ('),'if 1==2 (' | Set-Content $p -Encoding ascii
$p='wix/MoonlightSetup/Bundle.wxs'
(Get-Content $p -Raw) -replace '(?s)\\s*<MsiPackage Id="Moonlight_arm64".*?</MsiPackage>','' | Set-Content $p -Encoding ascii
'''
        writeFile file: 'ci-build-win.bat', text: '''@echo off
setlocal enableextensions
powershell -NoProfile -ExecutionPolicy Bypass -File ci-patch.ps1
set "VSPATH=C:\\Program Files (x86)\\Microsoft Visual Studio\\2022\\BuildTools"
set "WIX=C:\\wix"
set "DOTNET_ROOT=C:\\dotnet"
set "PATH=C:\\Program Files\\7-Zip;C:\\wix;C:\\dotnet;C:\\Program Files (x86)\\Microsoft Visual Studio\\2022\\BuildTools\\MSBuild\\Current\\Bin;%PATH%"
set "CI_VERSION=%GIT_SHA%"
set "COMMIT=%GIT_SHA_FULL%"
set "TAG=" & set "EXACT=" & set "DESC="
for /f "delims=" %%i in ('git describe --tags --abbrev=0 2^>nul') do set "TAG=%%i"
for /f "delims=" %%i in ('git describe --tags --exact-match 2^>nul') do set "EXACT=%%i"
for /f "delims=" %%i in ('git describe --tags --always 2^>nul') do set "DESC=%%i"
> ci-meta.properties echo TAG=%TAG%
>> ci-meta.properties echo EXACT=%EXACT%
>> ci-meta.properties echo DESC=%DESC%
>> ci-meta.properties echo COMMIT=%COMMIT%
>> ci-meta.properties echo SHORT=%GIT_SHA%

rem ===== x64 =====
set "PATH=C:\\Qt\\6.11.0\\msvc2022_64\\bin;%PATH%"
call "%VSPATH%\\VC\\Auxiliary\\Build\\vcvarsall.bat" x64
for /f "usebackq delims=" %%i in (`"%CD%\\scripts\\vswhere.exe" -latest -products * -find VC\\Redist\\MSVC\\*\\x64\\Microsoft.VC*.CRT`) do set "VC_REDIST_DLL_PATH=%%i"
call scripts\\build-arch.bat Release x64
if errorlevel 1 exit /b 1

rem ===== bundle (x64 only) =====
call scripts\\generate-bundle.bat Release
if errorlevel 1 exit /b 1

if not exist artifacts\\windows mkdir artifacts\\windows
for %%f in (build\\installer-Release\\MoonlightSetup-*.exe) do copy /y "%%f" "artifacts\\windows\\MoonlightSetup.exe" >nul
powershell -NoProfile -Command "Compress-Archive -Path 'build/deploy-x64-release/*' -DestinationPath 'artifacts/windows/Moonlight-Windows-x64.zip' -Force"
exit /b 0
'''
        bat 'ci-build-win.bat'
        archiveArtifacts artifacts: 'artifacts/windows/**, ci-meta.properties', allowEmptyArchive: true
        stash name: 'win', includes: 'artifacts/windows/**, ci-meta.properties'
      }
    }

    stage('Linux AppImage') {
      agent { label 'controller' }
      steps {
        checkout scm
        sh '''#!/bin/bash
set -euo pipefail
HOSTWS=$(printf '%s' "$WORKSPACE" | sed 's#/var/jenkins_home#/root/jenkins/home#')
docker run --rm -u "$(id -u):$(id -g)" -e HOME=/tmp -v "$HOSTWS":/src -w /src -e CI_VERSION="$GIT_SHA" -e COMMIT="$GIT_SHA_FULL" -e BUILD_NUMBER="$BUILD_NUMBER" -e APPIMAGE_EXTRACT_AND_RUN=1 moonlight-build:22.04 bash -lc 'scripts/build-appimage.sh'
mkdir -p artifacts/linux
cp build/installer-release/Moonlight-*-x86_64.AppImage artifacts/linux/Moonlight-x86_64.AppImage
ls -la artifacts/linux
'''
        archiveArtifacts artifacts: 'artifacts/linux/**', allowEmptyArchive: true
        stash name: 'lin', includes: 'artifacts/linux/**'
      }
    }

    stage('Linux AppImage arm64') {
      agent { label 'arm64' }
      steps {
        checkout scm
        sh '''#!/bin/bash
set -euo pipefail
docker run --rm -u "$(id -u):$(id -g)" -e HOME=/tmp -v "$PWD":/src -w /src -e CI_VERSION="$GIT_SHA" -e COMMIT="$GIT_SHA_FULL" -e BUILD_NUMBER="$BUILD_NUMBER" -e APPIMAGE_EXTRACT_AND_RUN=1 moonlight-build:22.04-arm64 bash -lc 'scripts/build-appimage.sh'
mkdir -p artifacts/linux_arm64
IMG=$(ls build/installer-release/Moonlight-*.AppImage | head -1)
cp "$IMG" artifacts/linux_arm64/Moonlight-arm64.AppImage
ls -la artifacts/linux_arm64
'''
        archiveArtifacts artifacts: 'artifacts/linux_arm64/**', allowEmptyArchive: true
        stash name: 'lin-arm64', includes: 'artifacts/linux_arm64/**'
      }
    }

    stage('Approve production publish') {
      agent { label 'controller' }
      when {
        expression { env.EFFECTIVE_CHANNEL == 'production' && env.DRY_RUN_FLAG != 'true' }
      }
      steps {
        script {
          def approvalMessage = """Publish PRODUCTION Moonlight?

Channel: production (stable)
Version: ${env.RELEASE_VERSION}
Tag: ${env.RELEASE_TAG}
Commit: ${env.GIT_SHA_FULL}
Build: ${env.BUILD_NUMBER}
Target: /pkgs/moonlight/${env.RELEASE_DIR}
Signing keys: OpenBao prod mount / path moonlight

This signs a schema-2 manifest with production keys and atomically updates
/moonlight/latest after validation."""
          input message: approvalMessage, ok: 'Approve production publish'
          env.PROD_APPROVED = 'true'
        }
      }
    }

    stage('Publish') {
      agent { label 'controller' }
      steps {
        unstash 'win'
        unstash 'lin'
        unstash 'lin-arm64'
        sh '''#!/bin/bash
set -euo pipefail
umask 077

WORK=""
SECRETS=""
STAGE_TMP=""
cleanup() {
  if [ -n "${SECRETS}" ]; then rm -rf "${SECRETS}"; fi
  if [ -n "${WORK}" ]; then rm -rf "${WORK}"; fi
  if [ -n "${STAGE_TMP}" ]; then rm -rf "${STAGE_TMP}"; fi
}
trap cleanup EXIT

if [ "${EFFECTIVE_CHANNEL}" = "staging" ]; then
  CHANNEL_ROOT="${PKGS_ROOT}/stg"
  MANIFEST_CHANNEL="staging"
  TARGET_DIR="${CHANNEL_ROOT}/${RELEASE_DIR}"
  URL_BASE="${PKGS_BASE_URL}/moonlight/stg/latest"
else
  CHANNEL_ROOT="${PKGS_ROOT}"
  MANIFEST_CHANNEL="stable"
  TARGET_DIR="${CHANNEL_ROOT}/${RELEASE_DIR}"
  URL_BASE="${PKGS_BASE_URL}/moonlight/${RELEASE_DIR}"
fi

WORK=$(mktemp -d "${WORKSPACE}/.publish.XXXXXX")
mkdir -p "${WORK}/assets/windows" "${WORK}/assets/linux" "${WORK}/assets/linux_arm64"
cp artifacts/windows/MoonlightSetup.exe "${WORK}/assets/windows/MoonlightSetup.exe"
cp artifacts/linux/Moonlight-x86_64.AppImage "${WORK}/assets/linux/Moonlight-x86_64.AppImage"
cp artifacts/linux_arm64/Moonlight-arm64.AppImage "${WORK}/assets/linux_arm64/Moonlight-arm64.AppImage"
chmod 644 "${WORK}/assets/windows/MoonlightSetup.exe" "${WORK}/assets/linux/Moonlight-x86_64.AppImage" "${WORK}/assets/linux_arm64/Moonlight-arm64.AppImage"
if [ ! -s "${WORK}/assets/windows/MoonlightSetup.exe" ] || [ ! -s "${WORK}/assets/linux/Moonlight-x86_64.AppImage" ] || [ ! -s "${WORK}/assets/linux_arm64/Moonlight-arm64.AppImage" ]; then
  echo "ERROR: build artifacts are missing or empty" >&2
  exit 1
fi

python3 scripts/prepare-update-manifest.py \
  --channel "${MANIFEST_CHANNEL}" \
  --version "${RELEASE_VERSION}" \
  --tag "${RELEASE_TAG}" \
  --commit "${GIT_SHA}" \
  --commit-full "${GIT_SHA_FULL}" \
  --build "${BUILD_NUMBER}" \
  --min-supported-build "${MIN_SUPPORTED_BUILD}" \
  --describe "${GIT_DESCRIBE}" \
  --url-base "${URL_BASE}" \
  --asset "windows=${WORK}/assets/windows/MoonlightSetup.exe" \
  --asset "linux=${WORK}/assets/linux/Moonlight-x86_64.AppImage" \
  --asset "linux_arm64=${WORK}/assets/linux_arm64/Moonlight-arm64.AppImage" \
  --output "${WORK}/manifest.unsigned.json"

python3 scripts/validate-update-manifest.py \
  --input "${WORK}/manifest.unsigned.json" \
  --expect-channel "${MANIFEST_CHANNEL}" \
  --expect-version "${RELEASE_VERSION}" \
  --asset-root "${WORK}/assets" \
  --allow-unsigned

if [ "${DRY_RUN_FLAG}" = "true" ]; then
  echo "DRY_RUN=true: skipped signing and /pkgs publish; would install ${TARGET_DIR} and point latest -> ${RELEASE_DIR}"
  exit 0
fi

if [ "${EFFECTIVE_CHANNEL}" = "production" ] && [ "${PROD_APPROVED:-false}" != "true" ]; then
  echo "ERROR: production publish requires prior Jenkins input approval" >&2
  exit 1
fi

SECRETS=$(mktemp -d "${WORKSPACE}/.signkeys.XXXXXX")
chmod 700 "${SECRETS}"
fetch_secret() {
  local field="$1"
  local out="$2"
  if [ "${MANIFEST_CHANNEL}" = "staging" ]; then
    OPENBAO_MOUNT_POINT=stg bao-get moonlight "$field" > "$out"
  else
    bao-get moonlight "$field" > "$out"
  fi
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
ED_ID=$(tr -d '\\r\\n' < "${SECRETS}/ed25519.id")
RSA_ID=$(tr -d '\\r\\n' < "${SECRETS}/rsa.id")
if [ -z "${ED_ID}" ] || [ -z "${RSA_ID}" ]; then
  echo "ERROR: OpenBao key ids are empty" >&2
  exit 1
fi

python3 scripts/sign-update-manifest.py \
  --input "${WORK}/manifest.unsigned.json" \
  --output "${WORK}/manifest.signed.json" \
  --ed25519-key "${SECRETS}/ed25519.pem" \
  --rsa-key "${SECRETS}/rsa.pem" \
  --ed25519-key-id "${ED_ID}" \
  --rsa-key-id "${RSA_ID}"

python3 scripts/validate-update-manifest.py \
  --input "${WORK}/manifest.signed.json" \
  --expect-channel "${MANIFEST_CHANNEL}" \
  --expect-version "${RELEASE_VERSION}" \
  --asset-root "${WORK}/assets" \
  --ed25519-key "${SECRETS}/ed25519.pem" \
  --rsa-key "${SECRETS}/rsa.pem"

rm -rf "${SECRETS}"
SECRETS=""

mkdir -p "${CHANNEL_ROOT}"
STAGE_TMP=$(mktemp -d "${CHANNEL_ROOT}/.tmp-${RELEASE_DIR}.XXXXXX")
cp -a "${WORK}/assets/." "${STAGE_TMP}/"
cp "${WORK}/manifest.signed.json" "${STAGE_TMP}/manifest.json"
printf '%s\\n' "${GIT_SHA}" > "${STAGE_TMP}/version"
chmod -R a+rX "${STAGE_TMP}"

python3 scripts/validate-update-manifest.py \
  --input "${STAGE_TMP}/manifest.json" \
  --expect-channel "${MANIFEST_CHANNEL}" \
  --expect-version "${RELEASE_VERSION}" \
  --asset-root "${STAGE_TMP}"

if [ "${EFFECTIVE_CHANNEL}" = "production" ]; then
  if [ -e "${TARGET_DIR}" ] || [ -L "${TARGET_DIR}" ]; then
    echo "ERROR: production version already exists: ${TARGET_DIR}; refusing to overwrite" >&2
    exit 1
  fi
  mv -T "${STAGE_TMP}" "${TARGET_DIR}"
  STAGE_TMP=""
else
  if [ -e "${TARGET_DIR}" ] || [ -L "${TARGET_DIR}" ]; then
    OLD_DIR="${CHANNEL_ROOT}/.old-${RELEASE_DIR}-${BUILD_NUMBER}-$$"
    mv -T "${TARGET_DIR}" "${OLD_DIR}"
    if ! mv -T "${STAGE_TMP}" "${TARGET_DIR}"; then
      mv -T "${OLD_DIR}" "${TARGET_DIR}" || true
      echo "ERROR: failed to replace staging version directory" >&2
      exit 1
    fi
    STAGE_TMP=""
    rm -rf "${OLD_DIR}"
  else
    mv -T "${STAGE_TMP}" "${TARGET_DIR}"
    STAGE_TMP=""
  fi
fi

LINK_TMP="${CHANNEL_ROOT}/.latest.${BUILD_NUMBER}.$$"
ln -sfn "${RELEASE_DIR}" "${LINK_TMP}"
mv -Tf "${LINK_TMP}" "${CHANNEL_ROOT}/latest"

echo "Published ${EFFECTIVE_CHANNEL} version=${RELEASE_VERSION} dir=${RELEASE_DIR} commit=${GIT_SHA_FULL} build=${BUILD_NUMBER}"
'''
      }
    }
  }
}
