#!/bin/bash
set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

# Target .app bundle
if [ -n "$1" ]; then
    APP_PATH="$1"
elif [ -n "$TARGET_BUILD_DIR" ] && [ -n "$PRODUCT_NAME" ]; then
    APP_PATH="$TARGET_BUILD_DIR/$PRODUCT_NAME.app"
else
    APP_PATH="$PROJECT_ROOT/build/macos/Build/Products/Debug/NexxPass.app"
fi

echo "[NexxPass CredentialProvider] Target app: $APP_PATH"

if [ ! -d "$APP_PATH" ]; then
    echo "[NexxPass CredentialProvider] Notice: Target app bundle not found at $APP_PATH yet."
    exit 0
fi

PLUGINS_DIR="$APP_PATH/Contents/PlugIns"
APPEX_DIR="$PLUGINS_DIR/NexxPassCredentialProvider.appex"
APPEX_CONTENTS="$APPEX_DIR/Contents"
APPEX_MACOS="$APPEX_CONTENTS/MacOS"

mkdir -p "$APPEX_MACOS"

# Determine target architecture
ARCH="$(uname -m)"
SWIFT_TARGET="${ARCH}-apple-macos11.0"

echo "[NexxPass CredentialProvider] Compiling CredentialProviderViewController for $SWIFT_TARGET..."

swiftc \
    -target "$SWIFT_TARGET" \
    -framework AuthenticationServices \
    -framework LocalAuthentication \
    -framework Security \
    -framework CryptoKit \
    -framework Cocoa \
    -framework AppKit \
    -emit-executable \
    "$SCRIPT_DIR/CredentialProviderExtension/CredentialProviderViewController.swift" \
    -o "$APPEX_MACOS/NexxPassCredentialProvider"

# Copy Info.plist
cp "$SCRIPT_DIR/CredentialProviderExtension/Info.plist" "$APPEX_CONTENTS/Info.plist"

# Codesign the extension
ENTITLEMENTS="$SCRIPT_DIR/CredentialProviderExtension/NexxPassCredentialProvider.entitlements"
SIGN_IDENTITY="${EXPANDED_CODE_SIGN_IDENTITY:-${CODE_SIGN_IDENTITY:--}}"

echo "[NexxPass CredentialProvider] Codesigning with identity: $SIGN_IDENTITY..."
codesign --force --sign "$SIGN_IDENTITY" --entitlements "$ENTITLEMENTS" "$APPEX_DIR"

# Register the plugin with pluginkit and LaunchServices
if [ -x "/usr/bin/pluginkit" ]; then
    /usr/bin/pluginkit -a "$APPEX_DIR" 2>/dev/null || true
fi

LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
if [ -x "$LSREGISTER" ]; then
    "$LSREGISTER" -f "$APP_PATH" 2>/dev/null || true
fi

echo "[NexxPass CredentialProvider] Successfully bundled and registered NexxPassCredentialProvider.appex."
