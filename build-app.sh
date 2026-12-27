#!/bin/zsh
# Builds Rawmance.app and the two command-line tools into ./build, for this Mac.
# scripts/release.sh sets UNIVERSAL and SIGN_IDENTITY to build the version people download.
set -euo pipefail
cd "$(dirname "$0")"

FLAGS=(-c release)
if [[ -n "${UNIVERSAL:-}" ]]; then
    FLAGS+=(--arch arm64 --arch x86_64 --scratch-path .build/universal)
fi
for product in Rawmance blur-score auto-edit; do swift build "${FLAGS[@]}" --product $product; done
BIN="$(swift build "${FLAGS[@]}" --show-bin-path)"

APP="build/Rawmance.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/Rawmance" "$APP/Contents/MacOS/Rawmance"
[ -f Resources/AppIcon.icns ] || ./scripts/make-icon.sh
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp "$BIN/blur-score" build/blur-score
cp "$BIN/auto-edit" build/auto-edit

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Rawmance</string>
    <key>CFBundleDisplayName</key><string>Rawmance</string>
    <key>CFBundleIdentifier</key><string>com.aminnoura.rawmance</string>
    <key>CFBundleExecutable</key><string>Rawmance</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>3.0.0</string>
    <key>CFBundleVersion</key><string>3</string>
    <key>LSMinimumSystemVersion</key><string>15.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.photography</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <!-- Local AI servers (Ollama / LM Studio) are plain http on localhost. -->
    <key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
    <key>NSLocalNetworkUsageDescription</key><string>Rawmance talks to AI models running on this Mac or your network (Ollama, LM Studio).</string>
    <key>NSRemovableVolumesUsageDescription</key><string>Rawmance reads photos on external drives to rate, find and edit them.</string>
</dict>
</plist>
PLIST

# Ad-hoc by default. Set SIGN_IDENTITY to a certificate name to sign with it.
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
if [[ "$SIGN_IDENTITY" == "-" ]]; then
    codesign --force --sign - "$APP"
else
    strip -x "$APP/Contents/MacOS/Rawmance"
    codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$APP"
fi
echo "Built: $(pwd)/$APP"
