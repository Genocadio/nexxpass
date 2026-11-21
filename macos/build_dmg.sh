#!/usr/bin/env bash
set -euo pipefail

# Builds NexxPass.app and packages it into a compressed macOS disk image (.dmg)
# with a drag-to-/Applications shortcut using macOS built-in hdiutil.
#
# Usage:
#   ./macos/build_dmg.sh            # Builds Release app and creates build/macos/NexxPass-macOS.dmg
#   ./macos/build_dmg.sh --debug    # Packages the Debug app into build/macos/NexxPass-macOS-debug.dmg

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "${ROOT_DIR}"

MODE="Release"
FLUTTER_FLAG="--release"
DMG_NAME="NexxPass-macOS.dmg"

if [[ "${1:-}" == "--debug" ]]; then
  MODE="Debug"
  FLUTTER_FLAG="--debug"
  DMG_NAME="NexxPass-macOS-debug.dmg"
fi

echo "==> [1/3] Building NexxPass.app (${MODE})..."
flutter build macos "${FLUTTER_FLAG}"

APP_PATH="${ROOT_DIR}/build/macos/Build/Products/${MODE}/NexxPass.app"
if [[ ! -d "${APP_PATH}" ]]; then
  echo "Error: Expected app bundle not found at ${APP_PATH}" >&2
  exit 1
fi

STAGING_DIR="$(mktemp -d -t nexxpass_dmg_staging)"
OUTPUT_DMG="${ROOT_DIR}/build/macos/${DMG_NAME}"

cleanup() {
  rm -rf "${STAGING_DIR}"
}
trap cleanup EXIT

echo "==> [2/3] Staging NexxPass.app and /Applications symlink..."
cp -R "${APP_PATH}" "${STAGING_DIR}/NexxPass.app"
ln -s /Applications "${STAGING_DIR}/Applications"

echo "==> [3/3] Creating compressed DMG at ${OUTPUT_DMG}..."
rm -f "${OUTPUT_DMG}"
hdiutil create \
  -volname "NexxPass" \
  -srcfolder "${STAGING_DIR}" \
  -ov \
  -format UDZO \
  "${OUTPUT_DMG}"

echo ""
echo "✓ DMG ready: ${OUTPUT_DMG}"
