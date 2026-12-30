#!/bin/sh
set -eu
cd "$(dirname "$0")"
mkdir -p dist
tmp=$(mktemp -d "$PWD/dist/build.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
app="$tmp/QuickLookPanel.app"
mkdir -p "$app/Contents/MacOS"
cp native/Info.plist "$app/Contents/"
cp LICENSE plugin/manifest.json plugin/bootstrap.js plugin/icon.svg plugin/prefs.js plugin/settings.* "$tmp/"
for arch in arm64 x86_64; do
  xcrun swiftc -swift-version 5 -O -target "$arch-apple-macosx14.0" native/*.swift -o "$tmp/$arch"
done
lipo -create "$tmp/arm64" "$tmp/x86_64" -output "$app/Contents/MacOS/QuickLookPanel"
codesign --force --sign - --timestamp=none "$app"
codesign --verify --strict "$app"
(cd "$tmp" && zip -q -X -r package.zip LICENSE manifest.json bootstrap.js icon.svg prefs.js settings.js settings.xhtml QuickLookPanel.app)
unzip -tq "$tmp/package.zip"
mv "$tmp/package.zip" dist/zotero-quick-look.xpi
echo "dist/zotero-quick-look.xpi"
