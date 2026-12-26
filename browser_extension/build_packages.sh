#!/bin/bash
set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DIST_DIR="$SCRIPT_DIR/dist"
TMP_CHROME="$DIST_DIR/.tmp_chromium"
TMP_FIREFOX="$DIST_DIR/.tmp_firefox"

rm -rf "$TMP_CHROME" "$TMP_FIREFOX"
mkdir -p "$TMP_CHROME" "$TMP_FIREFOX" "$DIST_DIR"

# Copy extension assets & source files
cp -R "$SCRIPT_DIR/assets" "$SCRIPT_DIR/src" "$SCRIPT_DIR/_locales" "$TMP_CHROME/"
cp -R "$SCRIPT_DIR/assets" "$SCRIPT_DIR/src" "$SCRIPT_DIR/_locales" "$TMP_FIREFOX/"

# Generate Chromium-specific manifest.json (service_worker only)
/usr/bin/python3 - "$SCRIPT_DIR/manifest.json" "$TMP_CHROME/manifest.json" "$TMP_FIREFOX/manifest.json" <<'PY'
import json
import sys

src_path, chrome_out, firefox_out = sys.argv[1], sys.argv[2], sys.argv[3]
with open(src_path, "r", encoding="utf-8") as f:
    base = json.load(f)

# 1. Chromium store manifest: service_worker only, no gecko block, no unpacked key, no Firefox-only theme_icons
chrome_manifest = json.loads(json.dumps(base))
chrome_manifest.pop("browser_specific_settings", None)
chrome_manifest.pop("key", None)
if "background" in chrome_manifest:
    chrome_manifest["background"].pop("scripts", None)
if "action" in chrome_manifest:
    chrome_manifest["action"].pop("theme_icons", None)

with open(chrome_out, "w", encoding="utf-8") as f:
    json.dump(chrome_manifest, f, indent=2)
    f.write("\n")

# 2. Firefox AMO manifest: background.scripts + gecko ID, no Chrome public key
firefox_manifest = json.loads(json.dumps(base))
firefox_manifest.pop("key", None)
if "background" in firefox_manifest:
    firefox_manifest["background"].pop("service_worker", None)

with open(firefox_out, "w", encoding="utf-8") as f:
    json.dump(firefox_manifest, f, indent=2)
    f.write("\n")
PY

rm -f "$DIST_DIR/nexxpass-chromium.zip" "$DIST_DIR/nexxpass-firefox.zip"
(cd "$TMP_CHROME" && zip -qr "$DIST_DIR/nexxpass-chromium.zip" assets src _locales manifest.json -x '*.DS_Store' -x '*.py')
(cd "$TMP_FIREFOX" && zip -qr "$DIST_DIR/nexxpass-firefox.zip" assets src _locales manifest.json -x '*.DS_Store' -x '*.py')

rm -rf "$TMP_CHROME" "$TMP_FIREFOX"

echo "✅ Built store-ready packages:"
echo "   • Chromium (Chrome / Edge / Brave): $DIST_DIR/nexxpass-chromium.zip"
echo "   • Firefox (Mozilla AMO):            $DIST_DIR/nexxpass-firefox.zip"
