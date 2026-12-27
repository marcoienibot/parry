#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app=.build/parry.app
codesign --verify --deep --strict "$app"
version=$(plutil -extract CFBundleShortVersionString raw -o - Resources/Info.plist)
file="parry-$version.dmg"

mkdir -p dist
stage=$(mktemp -d "$PWD/dist/.package.XXXXXXXX")
volume="$stage/volume"
cleanup() {
    # Never remove the staging directory while it contains a mounted volume.
    if [[ -d "$volume" ]]; then
        hdiutil detach -quiet "$volume" || hdiutil detach -force "$volume" || exit 1
    fi
    rm -rf "$stage"
}
trap cleanup EXIT

mkdir "$stage/root"
ditto "$app" "$stage/root/parry.app"
ln -s /Applications "$stage/root/Applications"
hdiutil create -quiet -volname parry -srcfolder "$stage/root" -format UDZO "$stage/$file"
hdiutil verify -quiet "$stage/$file"
hdiutil attach -quiet -readonly -nobrowse -noautoopen -mountpoint "$volume" "$stage/$file"

fail() {
    echo "$file: $*" >&2
    exit 1
}

contents="$volume/parry.app/Contents"
codesign --verify --deep --strict "$volume/parry.app"
[[ $(readlink "$volume/Applications") == /Applications ]] || fail "Missing or incorrect Applications shortcut"
for key in CFBundleIdentifier CFBundleShortVersionString CFBundleVersion CFBundleExecutable; do
    expected=$(plutil -extract "$key" raw -o - Resources/Info.plist)
    actual=$(plutil -extract "$key" raw -o - "$contents/Info.plist")
    [[ "$actual" == "$expected" ]] || fail "Expected $key $expected, found $actual"
done

# Signing an incomplete build succeeds, and the signature doesn't cover execute bits.
for tool in MacOS/parry Helpers/parry-speech; do
    [[ -x "$contents/$tool" ]] || fail "Missing or non-executable $tool"
done
# Some checkouts have no top-level license notices.
shopt -s nullglob
for resource in Frameworks/{libonnxruntime,libsherpa-onnx-c-api}.dylib \
    Resources/parry.icns Resources/*.svg Resources/*.txt Resources/*.lproj/Localizable.strings \
    Resources/Kokoro/{model.ort,model.int8.onnx,model.cfg,model.int8.cfg} \
    Resources/Kokoro/{tokens.txt,voices.bin,lexicon-zh.txt,LICENSE} \
    Resources/Kokoro/espeak-ng-data/{phondata,phonindex,phontab} \
    Resources/SpeechLicenses/{eSpeak-GPL,piper-phonemize,ONNX-Notices,ONNX-Runtime,Sherpa}.txt \
    Resources/SpeechLicenses/speech.md; do
    [[ -f "$contents/$resource" && -s "$contents/$resource" ]] || fail "Missing or empty $resource"
done

echo "Verified parry $version and its bundled speech resources in $file"
(cd "$stage" && shasum -a 256 "$file" > "$file.sha256")
mv "$stage/$file" "$stage/$file.sha256" dist/
