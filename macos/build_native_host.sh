#!/bin/bash
set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

if [ -n "$1" ]; then
    APP_PATH="$1"
elif [ -n "$TARGET_BUILD_DIR" ] && [ -n "$PRODUCT_NAME" ]; then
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

ARCH="$(uname -m)"
SWIFT_TARGET="${ARCH}-apple-macos11.0"

echo "[NexxPass NativeHost] Compiling nexxpass_native_host for $SWIFT_TARGET..."
swiftc \
    -target "$SWIFT_TARGET" \
    -framework Foundation \
    -emit-executable \
    "$SCRIPT_DIR/NativeMessagingHost/nexxpass_native_host.swift" \
    -o "$OUTPUT_BIN"

chmod +x "$OUTPUT_BIN"

SIGN_IDENTITY="${EXPANDED_CODE_SIGN_IDENTITY:-${CODE_SIGN_IDENTITY:--}}"
echo "[NexxPass NativeHost] Codesigning with identity: $SIGN_IDENTITY..."
codesign --force --sign "$SIGN_IDENTITY" "$OUTPUT_BIN"

echo "[NexxPass NativeHost] Successfully bundled $OUTPUT_BIN."
