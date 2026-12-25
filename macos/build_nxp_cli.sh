#!/bin/bash
# Builds the `nxp` command (cli/, docs/cli-env.md) into the app bundle at
# Contents/MacOS/nxp. Run by the Runner target's build phase, or by hand:
#   bash macos/build_nxp_cli.sh [path/to/NexxPass.app]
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
echo "[NexxPass nxp] Target app: $APP_PATH"
if [ ! -d "$APP_PATH" ]; then
    echo "[NexxPass nxp] Notice: Target app bundle not found at $APP_PATH yet."
    exit 0
fi

# Xcode runs build phases with a minimal PATH.
export PATH="$HOME/.cargo/bin:$PATH"
if ! command -v cargo >/dev/null 2>&1; then
    echo "[NexxPass nxp] Warning: cargo not found; the app is built without nxp." >&2
    exit 0
fi

OUTPUT_BIN="$APP_PATH/Contents/MacOS/nxp"
# Universal when both Rust targets are installed. NEXXPASS_HOST_ARCHS=arm64
# for a faster local build (shared with build_native_host.sh).
ARCHS="${NEXXPASS_HOST_ARCHS:-arm64 x86_64}"
INSTALLED="$(rustup target list --installed 2>/dev/null || true)"
SLICES=()
for ARCH in $ARCHS; do
    case "$ARCH" in
        arm64) TRIPLE=aarch64-apple-darwin ;;
        x86_64) TRIPLE=x86_64-apple-darwin ;;
        *) continue ;;
    esac
    if [ -n "$INSTALLED" ] && ! grep -qx "$TRIPLE" <<<"$INSTALLED"; then
        echo "[NexxPass nxp] Skipping $ARCH: rustup target $TRIPLE is not installed."
        continue
    fi
    echo "[NexxPass nxp] Compiling nxp for $ARCH..."
    MACOSX_DEPLOYMENT_TARGET=11.0 cargo build --release --quiet \
        --manifest-path "$PROJECT_ROOT/cli/Cargo.toml" --target "$TRIPLE"
    SLICES+=("$PROJECT_ROOT/cli/target/$TRIPLE/release/nxp")
done
if [ ${#SLICES[@]} -eq 0 ]; then
    echo "[NexxPass nxp] Error: no architecture could be built." >&2
    exit 1
fi
lipo -create "${SLICES[@]}" -output "$OUTPUT_BIN"
chmod +x "$OUTPUT_BIN"

# Like the native host: signed on its own, with NO entitlements. It runs from
# Terminal outside the sandbox and only talks to the app's socket.
SIGN_IDENTITY="${EXPANDED_CODE_SIGN_IDENTITY:-${CODE_SIGN_IDENTITY:--}}"
SIGN_FLAGS=(--force --sign "$SIGN_IDENTITY")
if [ "$SIGN_IDENTITY" != "-" ]; then
    SIGN_FLAGS+=(--options runtime --timestamp)
fi
codesign "${SIGN_FLAGS[@]}" "$OUTPUT_BIN"
if codesign -d --entitlements - --xml "$OUTPUT_BIN" 2>/dev/null | grep -q "<key>"; then
    echo "[NexxPass nxp] Error: nxp must carry no entitlements." >&2
    exit 1
fi
echo "[NexxPass nxp] Bundled $OUTPUT_BIN ($(lipo -archs "$OUTPUT_BIN"))."
