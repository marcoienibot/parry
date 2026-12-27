#!/bin/bash
# Run from the repository root with the app Contents directory as argument.
set -euo pipefail

contents=${1:?usage: scripts/prepare-speech.sh path/to/parry.app/Contents [--sources]}
cache=.work/speech
frameworks="$contents/Frameworks"
resources="$contents/Resources"
model="$resources/Kokoro"
licenses="$resources/SpeechLicenses"
mkdir -p "$cache/licenses" "$frameworks" "$contents/Helpers" "$resources" "$licenses"
temp=$(mktemp -d "$cache/stage.XXXXXXXX")
trap 'rm -rf "$temp"' EXIT

fetch() {
    local file="$cache/$1" hash=$2 url=$3
    if [[ ! -f $file ]]; then
        curl --fail --silent --show-error --location --retry 3 --proto '=https' "$url" -o "$temp/download"
        echo "$hash  $temp/download" | shasum -a 256 -c - >/dev/null
        mv "$temp/download" "$file"
    else
        echo "$hash  $file" | shasum -a 256 -c - >/dev/null
    fi
}

release=https://github.com/k2-fsa/sherpa-onnx/releases/download
raw=https://raw.githubusercontent.com
sherpa=k2-fsa/sherpa-onnx/v1.13.8
piper=csukuangfj/piper-phonemize/f3ff95afc03640bc1399e113e83361192a2fafb4
espeak=csukuangfj/espeak-ng/ed530aa113046142eb5115cf2fc9157854d0ffe1
runtime=microsoft/onnxruntime/v1.28.2
lib=sherpa-onnx-v1.13.8-osx-arm64-shared-lib
weights=kokoro-int8-multi-lang-v1_0
full=kokoro-multi-lang-v1_0
fetch sherpa.tar.bz2 ae77050cdae565496059d96f5ab33d77b397a0864282a4e4a26e3b3b3effb948 "$release/v1.13.8/$lib.tar.bz2"
fetch kokoro.tar.bz2 72c347230107ef8a31098ec4d468a605244beef5f1ed00db97efa13518800653 "$release/tts-models/$weights.tar.bz2"
fetch kokoro-full.tar.bz2 60703707bc05ccd48d60e1eb723f38b07d6e474795a0b6a588d7220400e0f7a4 "$release/tts-models/$full.tar.bz2"
fetch c-api.h 2a1b95084be8fd1deb3228fcad2fd3f7f0258b64582f7402281ec174c7b7f4ce "$raw/$sherpa/sherpa-onnx/c-api/c-api.h"
fetch licenses/eSpeak-GPL.txt 8ceb4b9ee5adedde47b31e975c1d90c73ad27b6b165a1dcd80c7c545eb65b903 "$raw/$espeak/COPYING"
fetch licenses/piper-phonemize.txt 13746d509d74e55ea2265fbef204bb7cdbf84a8315b0207e988326cb54387028 "$raw/$piper/LICENSE.md"
fetch licenses/ONNX-Notices.txt 0e07b95f3a8d6230037707c5c4a2b554d12c4cb67369669ac255635528ffcee2 "$raw/$runtime/ThirdPartyNotices.txt"
fetch licenses/ONNX-Runtime.txt 2f07c72751aed99790b8a4869cf2311df85a860b22ded05fa22803587a48922c "$raw/$runtime/LICENSE"
fetch licenses/Sherpa.txt cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30 "$raw/$sherpa/LICENSE"

tar xjf "$cache/sherpa.tar.bz2" -C "$temp"
tar xjf "$cache/kokoro.tar.bz2" -C "$temp"
# Both v1.0 archives have identical voices, language data and licenses.
tar xjf "$cache/kokoro-full.tar.bz2" -C "$temp" "$full/model.onnx"
scripts/add-word-timing.py "$temp/$weights/model.int8.onnx"
scripts/add-word-timing.py "$temp/$full/model.onnx"
cp "$temp/$lib/lib/"{libonnxruntime,libsherpa-onnx-c-api}.dylib "$frameworks/"
rm -rf "$model"
mkdir "$model"
cp -R "$temp/$weights/"{model.int8.onnx,tokens.txt,voices.bin,espeak-ng-data,lexicon-zh.txt,LICENSE} "$model/"
# Idle threads sleep instead of spinning. Full precision also uses its weights from the
# mapped file, without repacking or copying them, which saves memory.
echo SessionConfig.session.intra_op.allow_spinning=0 | tee "$model/model.int8.cfg" > "$model/model.cfg"
printf 'SessionConfig.session.%s=1\n' disable_prepacking use_memory_mapped_ort_model \
    use_ort_model_bytes_for_initializers >> "$model/model.cfg"
cp "$cache/licenses/"{eSpeak-GPL,piper-phonemize,ONNX-Notices,ONNX-Runtime,Sherpa}.txt docs/speech.md "$licenses/"

helper="$contents/Helpers/parry-speech"
xcrun clang -O2 -Wall -Wextra -arch arm64 -mmacosx-version-min=27.0 -I"$cache" Sources/CSherpa/main.c \
    -L"$frameworks" -lsherpa-onnx-c-api -Wl,-rpath,@executable_path/../Frameworks -o "$helper"
for file in "$frameworks/"{libonnxruntime,libsherpa-onnx-c-api}.dylib "$helper"; do
    codesign --force --sign - "$file"
done

# ONNX Runtime can only map models in its own format, so let the helper load the original and save it.
helper=$(realpath "$helper")
(
    cd "$temp/$weights"
    mv "../$full/model.onnx" model.ort
    printf 'SessionConfig.session.%s\n' load_model_format=ONNX save_model_format=ORT \
        optimized_model_filepath=mapped.ort > model.cfg
    "$helper" < /dev/null
)
mv "$temp/$weights/mapped.ort" "$model/model.ort"

if [[ ${2-} == --sources ]]; then
    fetch espeak.zip e4e262cbe34f7fe21f91f1ba3397f2728e1f30eafbae7853f2b753a9ed13f0dd "https://github.com/${espeak%/*}/archive/${espeak##*/}.zip"
    fetch piper.zip d9cca4e2bdc7d6dd8dffb96a4668283dbd3f77a9c194a3e530c1e8eba9406a5d "https://github.com/${piper%/*}/archive/${piper##*/}.zip"
    fetch sherpa.zip b63b7613812346f2d1396a3a7f94accd47539e3dadc3ea385ba6474c70ab9897 https://github.com/k2-fsa/sherpa-onnx/archive/refs/tags/v1.13.8.zip
    zip -q "$temp/parry-speech-sources.zip" Sources/CSherpa/main.c scripts/{prepare-speech.sh,add-word-timing.py} docs/speech.md
    zip -qj0 "$temp/parry-speech-sources.zip" "$cache/"{espeak,piper,sherpa}.zip
    mv "$temp/parry-speech-sources.zip" "$cache/"
fi
