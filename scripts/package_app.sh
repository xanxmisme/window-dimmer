#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

CONFIG="release"
while [[ $# -gt 0 ]]; do
    case "$1" in
        --debug)
            CONFIG="debug"
            shift
            ;;
        -h|--help)
            echo "Usage: $0 [--debug]"
            exit 0
            ;;
        *)
            echo "Unknown option: $1" >&2
            echo "Usage: $0 [--debug]" >&2
            exit 1
            ;;
    esac
done

APP_BUNDLE="${REPO_ROOT}/WindowDimmer.app"
CONTENTS_DIR="${APP_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"
INFO_PLIST="${REPO_ROOT}/Resources/Info.plist"

if [[ ! -f "${INFO_PLIST}" ]]; then
    echo "Error: Info.plist not found at ${INFO_PLIST}" >&2
    exit 1
fi

plutil -lint "${INFO_PLIST}" >/dev/null

echo "Building WindowDimmer (${CONFIG})..."
swift build --package-path "${REPO_ROOT}" -c "${CONFIG}"
BIN_DIR="$(swift build --package-path "${REPO_ROOT}" -c "${CONFIG}" --show-bin-path)"
EXECUTABLE_PATH="${BIN_DIR}/WindowDimmer"

if [[ ! -f "${EXECUTABLE_PATH}" ]]; then
    echo "Error: Built executable not found at ${EXECUTABLE_PATH}" >&2
    exit 1
fi

echo "Assembling ${APP_BUNDLE}..."
rm -rf "${APP_BUNDLE}"
mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}"

cp "${EXECUTABLE_PATH}" "${MACOS_DIR}/WindowDimmer"
chmod +x "${MACOS_DIR}/WindowDimmer"
cp "${INFO_PLIST}" "${CONTENTS_DIR}/Info.plist"
printf 'APPL????' > "${CONTENTS_DIR}/PkgInfo"

echo "Signing ${APP_BUNDLE} (ad-hoc, no entitlements)..."
codesign --force --deep --sign - "${APP_BUNDLE}"

echo "Verifying code signature..."
codesign --verify --verbose=2 "${APP_BUNDLE}"

ENTITLEMENTS_OUTPUT="$(codesign -d --entitlements - "${APP_BUNDLE}" 2>&1 || true)"
if echo "${ENTITLEMENTS_OUTPUT}" | grep -qiE 'screen-recording|screencapture|TCC'; then
    echo "Error: Unexpected screen-recording entitlement detected:" >&2
    echo "${ENTITLEMENTS_OUTPUT}" >&2
    exit 1
fi

echo "Successfully packaged: ${APP_BUNDLE}"
