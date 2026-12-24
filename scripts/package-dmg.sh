#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app=.build/parry.app
codesign --verify --deep --strict "$app"
version=$(plutil -extract CFBundleShortVersionString raw -o - "$app/Contents/Info.plist")
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
ditto "$app" "$stage/parry.app"
ln -s /Applications "$stage/Applications"
mkdir -p dist
file="parry-$version.dmg"
hdiutil create -quiet -volname parry -srcfolder "$stage" -format UDZO -ov "dist/$file"
hdiutil verify "dist/$file"
(cd dist && shasum -a 256 "$file" > "$file.sha256")
