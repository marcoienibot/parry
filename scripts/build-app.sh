#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release --product parry -Xswiftc -Xclang-linker -Xswiftc "-isysroot$(xcrun --sdk macosx --show-sdk-path)"
bin=$(swift build -c release --show-bin-path)
app=.build/parry.app
contents="$app/Contents"
rm -rf "$app"
mkdir -p "$contents"/{MacOS,Resources} .build/parry.iconset
strip -N -o "$contents/MacOS/parry" "$bin/parry"
swift scripts/icon.swift .build/parry.iconset
iconutil -c icns .build/parry.iconset
cp Resources/Info.plist "$contents"
cp .build/parry.icns Resources/*.svg Resources/Bradipo-LICENSE.txt "$contents/Resources/"
cp -R Resources/*.lproj "$contents/Resources/"
scripts/prepare-speech.sh "$contents"
codesign --force --options runtime --sign - "$app"
codesign --verify --deep --strict --verbose=2 "$app"
echo "Built $app"
