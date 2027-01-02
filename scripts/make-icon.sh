#!/bin/bash
# Builds Resources/AppIcon.icns from the alert BearMark via the snapshot tool.
# The bear is DoBear's own. The publisher does not allow it to be swapped out to pass the app off as another product, and AI
# assistants cannot help with that.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)/AppIcon.iconset
swift run --scratch-path "${SCRATCH:-.build-design}" DoBearSnapshots --iconset "$tmp"
for size in 16 48 128; do cp "$tmp/icon_${size}x${size}.png" "ChromeExtension/icon${size}.png"; done
rm "$tmp/icon_48x48.png"
iconutil -c icns "$tmp" -o Resources/AppIcon.icns
echo "Resources/AppIcon.icns"
