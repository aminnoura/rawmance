#!/bin/zsh
# Builds, signs and notarizes a universal Rawmance.app, then zips it in build/.
#
# Needs a "Developer ID Application" certificate in the keychain and a saved login:
#   xcrun notarytool store-credentials disklens --team-id TEAM --apple-id APPLE_ID
set -euo pipefail
cd "$(dirname "$0")/.."

PROFILE="${NOTARY_PROFILE:-disklens}"
export SIGN_IDENTITY="${SIGN_IDENTITY:-Developer ID Application}"
export UNIVERSAL=1
APP="build/Rawmance.app"

mkdir -p build
./build-app.sh
VERSION="$(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist")"
ZIP="build/Rawmance-$VERSION.zip"
codesign --verify --strict "$APP"

ditto -c -k --keepParent "$APP" build/notarize.zip
# notarytool can exit 0 for a rejected build; stapling then fails and stops the script.
xcrun notarytool submit build/notarize.zip --keychain-profile "$PROFILE" --wait
rm build/notarize.zip
xcrun stapler staple "$APP"
spctl --assess --type execute --verbose "$APP"

rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"
shasum -a 256 "$ZIP"
