#!/bin/zsh
# Regenerates Resources/AppIcon.icns from Sources/Rawmance/AppLogo.swift.
set -euo pipefail
cd "$(dirname "$0")/.."
TMP="$(mktemp -d)"
swiftc -parse-as-library -O Sources/Rawmance/AppLogo.swift scripts/icongen.swift -o "$TMP/icongen"
"$TMP/icongen" "$TMP/AppIcon.iconset"
mkdir -p Resources
iconutil -c icns "$TMP/AppIcon.iconset" -o Resources/AppIcon.icns
cp "$TMP/AppIcon.iconset/icon_512x512@2x.png" Resources/AppIcon-1024.png
rm -rf "$TMP"
echo "Wrote Resources/AppIcon.icns"
