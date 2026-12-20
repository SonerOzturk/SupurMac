#!/bin/zsh
# Dağıtım paketi: imzalı (Developer ID), noter onaylı (notarized) ve zımbalı (stapled) build/SupurMac-<sürüm>.dmg
# Gerekenler: login anahtar zincirinde "Developer ID Application" sertifikası ve
#             `xcrun notarytool store-credentials supurmac-notary ...` ile kaydedilmiş profil.
set -euo pipefail
cd "$(dirname "$0")"

IDENTITY="${IDENTITY:-Developer ID Application: Soner Ozturk (454ZGL36E4)}"
PROFILE="${NOTARY_PROFILE:-supurmac-notary}"
VERSION=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Info.plist)
APP=build/SupurMac.app
DMG="build/SupurMac-$VERSION.dmg"
WORK=build/release
rm -rf "$WORK" "$DMG"; mkdir -p "$WORK"

echo "▸ Derleniyor (Apple Silicon + Intel)"
./build.sh >/dev/null
swift build -c release --arch arm64 --arch x86_64 >/dev/null
UNIVERSAL="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/SupurMac"
cp "$UNIVERSAL" "$APP/Contents/MacOS/SupurMac"
lipo -info "$APP/Contents/MacOS/SupurMac"

echo "▸ İmzalanıyor"
codesign --force --options runtime --timestamp --sign "$IDENTITY" "$APP"
codesign --verify --strict --verbose=2 "$APP"

echo "▸ Uygulama noter onayına gönderiliyor"
ditto -c -k --keepParent "$APP" "$WORK/SupurMac.zip"
xcrun notarytool submit "$WORK/SupurMac.zip" --keychain-profile "$PROFILE" --wait
xcrun stapler staple "$APP"

echo "▸ DMG hazırlanıyor"
STAGE="$WORK/dmg"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "SupurMac $VERSION" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
codesign --force --timestamp --sign "$IDENTITY" "$DMG"

echo "▸ DMG noter onayına gönderiliyor"
xcrun notarytool submit "$DMG" --keychain-profile "$PROFILE" --wait
xcrun stapler staple "$DMG"

echo "▸ Gatekeeper denetimi"
spctl --assess --type execute --verbose=2 "$APP"
spctl --assess --type open --context context:primary-signature --verbose=2 "$DMG"
rm -rf "$WORK"
echo "Hazır: $PWD/$DMG"
