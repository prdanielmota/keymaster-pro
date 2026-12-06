#!/bin/zsh
# A release build of KeyMaster Pro for other Macs: universal, signed with a Developer ID (hardened runtime with
# Tools/release.entitlements, timestamp), notarized, stapled, zipped into Release/.
# Needs IDENTITY (a "Developer ID Application: ..." certificate in the keychain) and PROFILE (a notarytool
# keychain profile).
set -eu
cd "${0:A:h}/.."
: "${IDENTITY:?Set IDENTITY to your Developer ID Application certificate}"
: "${PROFILE:?Set PROFILE to your notarytool keychain profile}"
W=$(mktemp -d -t cuescreensrelease)
MCPB_IDENTITY="$IDENTITY" Tools/make_mcpb.sh
Tools/make_app.sh release
APP="Release/KeyMaster Pro.app"
codesign --force --deep --options runtime --timestamp \
  --entitlements Tools/release.entitlements --sign "$IDENTITY" "$APP"
codesign --verify --deep --strict "$APP"
ditto -c -k --sequesterRsrc --keepParent "$APP" $W/notary.zip
xcrun notarytool submit $W/notary.zip --keychain-profile $PROFILE --no-s3-acceleration --wait
xcrun stapler staple "$APP"
spctl --assess --type execute --verbose=2 "$APP"
OUT="Release/KeyMaster Pro $(date +%Y-%m-%d).zip"
rm -f "$OUT"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$OUT"
print "Signed, notarized and stapled: $OUT"
