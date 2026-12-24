# Local speech

parry runs the 8-bit version of [Kokoro 82M v1.0](https://huggingface.co/hexgrad/Kokoro-82M) from the [sherpa-onnx model collection](https://github.com/k2-fsa/sherpa-onnx/releases/tag/tts-models). The weights and voices are bundled. Nothing is downloaded or uploaded while reading. Speech is generated a phrase at a time. Kokoro highlights estimate word boundaries from each phrase’s duration. Installed macOS voices supply word ranges through the system speech synthesizer.

Choose the voice that matches the text. The 49 Kokoro choices cover American and British English, Spanish, French, Hindi, Italian, Brazilian Portuguese and Mandarin. This build omits the model’s Japanese voices because the phonemizer reads kanji as Chinese. For other languages or more precise word highlighting, choose an installed macOS voice. Changing the interface language does not change the voice.

Only two inference threads run. The app prepares one phrase ahead and closes the helper after 20 seconds without a request. Stopping a reading interrupts playback immediately and terminates any in-progress inference. Neither captured text nor synthesized audio is saved to a file.

## Testing the packaged model

With a built app, run `PARRY_TEST_CONTENTS="$PWD/.build/parry.app/Contents" swift test --filter speech` from the repository root. This checks the signed helper in every offered locale, speed changes, range mapping and cancellation. The tests inspect WAV bytes without routing audio to the speakers.

## Building the helper

Run `scripts/prepare-speech.sh path/to/parry.app/Contents --sources` from the repository root on Apple silicon with the macOS 27 Command Line Tools. The script checks downloaded archives and notices against pinned SHA-256 digests, builds the helper, signs its libraries and executable, and writes `.work/speech/parry-speech-sources.zip` for redistribution alongside the DMG. Omit `--sources` for a local development build.

The stand-alone parry-speech helper is distributed under GPL-3.0-or-later without warranty. It reads UTF-8 input from a private pipe and writes PCM WAV output. See the [parry release](https://github.com/marcoienibot/parry/releases) for source archives, build instructions and the app source. The helper's linked libraries include the components below. The app contains licenses and notices in Contents/Resources/SpeechLicenses and the model license in Contents/Resources/Kokoro.

- [sherpa-onnx 1.13.8](https://github.com/k2-fsa/sherpa-onnx/tree/v1.13.8) by the sherpa-onnx contributors, Apache-2.0. To rebuild the arm64 shared libraries use the source archive's `.github/workflows/macos.yaml` instructions for the shared build with TTS. The pinned transitive sources and build options are in its `cmake` directory.
- [eSpeak NG](https://github.com/csukuangfj/espeak-ng/tree/ed530aa113046142eb5115cf2fc9157854d0ffe1) by Jonathan Duddington and contributors, GPL-3.0-or-later. Includes pronunciation data.
- [piper-phonemize](https://github.com/csukuangfj/piper-phonemize/tree/f3ff95afc03640bc1399e113e83361192a2fafb4) by Michael Hansen, MIT.
- [ONNX Runtime 1.28.2](https://github.com/microsoft/onnxruntime/tree/v1.28.2) by Microsoft, MIT.
- Kokoro by hexgrad, Apache-2.0.
