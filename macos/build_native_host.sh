#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

if [ -n "${1:-}" ]; then
    APP_PATH="$1"
elif [ -n "${TARGET_BUILD_DIR:-}" ] && [ -n "${PRODUCT_NAME:-}" ]; then
    APP_PATH="$TARGET_BUILD_DIR/$PRODUCT_NAME.app"
else
    APP_PATH="$PROJECT_ROOT/build/macos/Build/Products/Debug/NexxPass.app"
fi

echo "[NexxPass NativeHost] Target app: $APP_PATH"

if [ ! -d "$APP_PATH" ]; then
    echo "[NexxPass NativeHost] Notice: Target app bundle not found at $APP_PATH yet."
    exit 0
fi

MACOS_DIR="$APP_PATH/Contents/MacOS"
OUTPUT_BIN="$MACOS_DIR/nexxpass_native_host"
mkdir -p "$MACOS_DIR"

# Universal, like the app. NEXXPASS_HOST_ARCHS=arm64 for a faster local build.
ARCHS="${NEXXPASS_HOST_ARCHS:-arm64 x86_64}"
WORK_DIR="$(mktemp -d -t nexxpass_host)"
trap 'rm -rf "$WORK_DIR"' EXIT
SLICES=()
for ARCH in $ARCHS; do
    echo "[NexxPass NativeHost] Compiling nexxpass_native_host for $ARCH..."
    swiftc \
        -target "${ARCH}-apple-macos11.0" \
        -O \
        -framework Foundation \
        -emit-executable \
        "$SCRIPT_DIR/NativeMessagingHost/nexxpass_native_host.swift" \
        -o "$WORK_DIR/nexxpass_native_host-$ARCH"
    SLICES+=("$WORK_DIR/nexxpass_native_host-$ARCH")
done
lipo -create "${SLICES[@]}" -output "$OUTPUT_BIN"
chmod +x "$OUTPUT_BIN"

# Signed on its own, before the app, and deliberately with NO entitlements.
# The browser launches this helper directly; macOS kills (SIGKILL, "Code has
# restricted entitlements") any helper carrying a restricted entitlement such
# as keychain-access-groups without a provisioning profile of its own. It needs
# none: it only relays to the app's socket. Notarization does need the
# hardened runtime and a secure timestamp, which an ad-hoc signature can't have.
SIGN_IDENTITY="${EXPANDED_CODE_SIGN_IDENTITY:-${CODE_SIGN_IDENTITY:--}}"
SIGN_FLAGS=(--force --sign "$SIGN_IDENTITY")
if [ "$SIGN_IDENTITY" != "-" ]; then
    SIGN_FLAGS+=(--options runtime --timestamp)
fi
echo "[NexxPass NativeHost] Codesigning with identity: $SIGN_IDENTITY..."
codesign "${SIGN_FLAGS[@]}" "$OUTPUT_BIN"
codesign --verify --strict "$OUTPUT_BIN"

if codesign -d --entitlements - --xml "$OUTPUT_BIN" 2>/dev/null | grep -q "<key>"; then
    echo "[NexxPass NativeHost] Error: the helper must carry no entitlements." >&2
    exit 1
fi

echo "[NexxPass NativeHost] Successfully bundled $OUTPUT_BIN ($(lipo -archs "$OUTPUT_BIN"))."
