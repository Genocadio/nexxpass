#!/bin/bash
# Builds NexxPassCredentialProvider.appex into the app's PlugIns folder.
#
# An app extension is a bundle with a Mach-O, an Info.plist and a signature, so
# swiftc is enough; it needs no Xcode target. What it does need, and what the
# plain `-emit-executable` build lacked, is the extension entry point:
#   -parse-as-library               no top-level `main`
#   -Xlinker -e -Xlinker _NSExtensionMain
# Without it the bundle registers and is then never asked to do anything.
# A correct build, run directly, says "An XPC Service cannot be run directly".
#
# AutoFill only lists the extension once it carries the restricted
# `autofill-credential-provider` entitlement, which macOS honours only with a
# provisioning profile embedded. Pass one with NEXXPASS_APPEX_PROFILE=/path to
# a .provisionprofile; without it the extension is built and signed but stays
# out of AutoFill & Passwords.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
SRC_DIR="$SCRIPT_DIR/CredentialProviderExtension"

# Target .app bundle
if [ -n "${1:-}" ]; then
    APP_PATH="$1"
elif [ -n "${TARGET_BUILD_DIR:-}" ] && [ -n "${PRODUCT_NAME:-}" ]; then
    APP_PATH="$TARGET_BUILD_DIR/$PRODUCT_NAME.app"
else
    APP_PATH="$PROJECT_ROOT/build/macos/Build/Products/Debug/NexxPass.app"
fi

log() { echo "[NexxPass CredentialProvider] $*"; }
log "Target app: $APP_PATH"

if [ ! -d "$APP_PATH" ]; then
    log "Notice: Target app bundle not found at $APP_PATH yet."
    exit 0
fi

APPEX_NAME="NexxPassCredentialProvider"
APPEX_DIR="$APP_PATH/Contents/PlugIns/$APPEX_NAME.appex"
APPEX_CONTENTS="$APPEX_DIR/Contents"
APPEX_MACOS="$APPEX_CONTENTS/MacOS"
WORK_DIR="$(mktemp -d -t nexxpass_appex)"
trap 'rm -rf "$WORK_DIR"' EXIT

rm -rf "$APPEX_DIR"
mkdir -p "$APPEX_MACOS"

# Universal: one slice per architecture, then lipo. Set NEXXPASS_APPEX_ARCHS
# to a single arch for a faster local build.
ARCHS="${NEXXPASS_APPEX_ARCHS:-arm64 x86_64}"
SLICES=()
for ARCH in $ARCHS; do
    log "Compiling for $ARCH..."
    swiftc \
        -target "${ARCH}-apple-macos11.0" \
        -module-name "$APPEX_NAME" \
        -parse-as-library \
        -application-extension \
        -O \
        -framework AuthenticationServices \
        -framework LocalAuthentication \
        -framework Security \
        -framework CryptoKit \
        -framework Cocoa \
        -Xlinker -e -Xlinker _NSExtensionMain \
        "$SRC_DIR/CredentialProviderViewController.swift" \
        "$SCRIPT_DIR/Runner/FillPeer.swift" \
        -o "$WORK_DIR/$APPEX_NAME-$ARCH"
    SLICES+=("$WORK_DIR/$APPEX_NAME-$ARCH")
done
lipo -create "${SLICES[@]}" -output "$APPEX_MACOS/$APPEX_NAME"

cp "$SRC_DIR/Info.plist" "$APPEX_CONTENTS/Info.plist"

# Entitlements: the checked-in file holds what works with any signature
# (sandbox, App Group). The AutoFill capability is added only with a profile,
# since a restricted entitlement without one gets the extension killed.
ENTITLEMENTS="$WORK_DIR/$APPEX_NAME.entitlements"
cp "$SRC_DIR/$APPEX_NAME.entitlements" "$ENTITLEMENTS"
if [ -n "${NEXXPASS_APPEX_PROFILE:-}" ]; then
    if [ ! -f "$NEXXPASS_APPEX_PROFILE" ]; then
        log "Error: NEXXPASS_APPEX_PROFILE not found: $NEXXPASS_APPEX_PROFILE" >&2
        exit 1
    fi
    cp "$NEXXPASS_APPEX_PROFILE" "$APPEX_CONTENTS/embedded.provisionprofile"
    /usr/libexec/PlistBuddy -c \
        "Add :com.apple.developer.authentication-services.autofill-credential-provider bool true" \
        "$ENTITLEMENTS"
    log "Embedded provisioning profile; AutoFill capability on."
else
    log "No NEXXPASS_APPEX_PROFILE: AutoFill capability off (extension won't be listed)."
fi

# Every macOS app extension must be sandboxed, or it never appears in
# AutoFill & Passwords, with no error anywhere.
if ! /usr/libexec/PlistBuddy -c "Print :com.apple.security.app-sandbox" "$ENTITLEMENTS" 2>/dev/null | grep -q true; then
    log "Error: the extension's entitlements must turn on com.apple.security.app-sandbox" >&2
    exit 1
fi

SIGN_IDENTITY="${EXPANDED_CODE_SIGN_IDENTITY:-${CODE_SIGN_IDENTITY:--}}"
SIGN_FLAGS=(--force --sign "$SIGN_IDENTITY" --entitlements "$ENTITLEMENTS")
if [ "$SIGN_IDENTITY" != "-" ]; then
    # Notarization requires the hardened runtime and a secure timestamp.
    SIGN_FLAGS+=(--options runtime --timestamp)
fi
log "Codesigning with identity: $SIGN_IDENTITY..."
codesign "${SIGN_FLAGS[@]}" "$APPEX_DIR"
codesign --verify --strict "$APPEX_DIR"

# Register the plugin with pluginkit and LaunchServices
if [ -x "/usr/bin/pluginkit" ]; then
    /usr/bin/pluginkit -a "$APPEX_DIR" 2>/dev/null || true
fi

LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
if [ -x "$LSREGISTER" ]; then
    "$LSREGISTER" -f "$APP_PATH" 2>/dev/null || true
fi

log "Built and registered $APPEX_NAME.appex ($(lipo -archs "$APPEX_MACOS/$APPEX_NAME"))."
