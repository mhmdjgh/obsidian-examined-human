#!/bin/bash
# Archives the iPhone app without a signing identity and packs it as an .ipa for personal sideloading
# (AltStore, SideStore, Sideloadly or Xcode re-sign it with the person's own Apple ID). Ad-hoc signatures
# keep the App Group entitlements visible to those tools. Run from the repository root on macOS, after
# `node ios/web-build.mjs` and `xcodegen generate` in ios/.
set -euo pipefail
OUT=ios/build/release
rm -rf "$OUT"
mkdir -p "$OUT"
xcodebuild archive \
  -project ios/ExaminedHuman.xcodeproj -scheme ExaminedHuman -configuration Release \
  -destination 'generic/platform=iOS' -archivePath "$OUT/ExaminedHuman.xcarchive" \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" | tail -n 25
APP="$OUT/ExaminedHuman.xcarchive/Products/Applications/ExaminedHuman.app"
test -d "$APP/PlugIns/Widgets.appex" && test -d "$APP/PlugIns/Share.appex" && test -f "$APP/web/index.html"
codesign --force --sign - --entitlements ios/Widgets/Widgets.entitlements "$APP/PlugIns/Widgets.appex"
codesign --force --sign - --entitlements ios/Share/Share.entitlements "$APP/PlugIns/Share.appex"
codesign --force --sign - --entitlements ios/App/App.entitlements "$APP"
codesign --verify --deep --strict "$APP"
# iPhone only, as built: no iPad (device family 2) and no Mac.
/usr/libexec/PlistBuddy -c 'Print :UIDeviceFamily' "$APP/Info.plist"
mkdir -p "$OUT/ipa/Payload"
cp -R "$APP" "$OUT/ipa/Payload/"
VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Info.plist")
(cd "$OUT/ipa" && zip -qry "../ExaminedHuman-$VERSION-unsigned.ipa" Payload)
ls -l "$OUT"/*.ipa
