# Local speech

parry reads with installed macOS voices or with [Kokoro 82M v1.0](https://huggingface.co/hexgrad/Kokoro-82M) in [two precisions](https://k2-fsa.github.io/sherpa/onnx/tts/pretrained_models/kokoro.html). The app contains the helper that runs Kokoro and its language data. It downloads the model and the voices when you ask for them in Settings. Nothing is downloaded or uploaded while reading.

In English recipes, Kokoro reads “1/2 cup” as “one half cup” and “1 1/2 cups” as “one and one half cups”.
Kokoro and macOS voices skip phonetic spellings such as “[ˈlɪzbən]” but read single sounds such as “[ə]”.

parry sends Kokoro whole sentences when they fit in one request. This avoids pauses in the middle of a sentence, but a longer sentence can take more time to start, especially after a short one. The shortcut starts loading the model while parry is still looking for text. For long passages, parry prefers to split at punctuation, then between words. It leaves a shorter pause at those splits than between sentences, so that a split sentence doesn’t sound finished. Kokoro pauses between bullet points and numbered items on separate lines. Numbering can start anywhere at the beginning of a selection. Later lists start at one after a blank line or a colon. Kokoro joins words wrapped at soft hyphens. In English, it also joins familiar endings across a line break, as in “gov-” followed by “ernment”, and leaves other hard hyphens at line breaks alone. Kokoro highlights estimate word boundaries from the length of each word, leaving out the silence around each phrase. Installed macOS voices supply word ranges through the system speech synthesizer. The ranges that Arabic, Finnish and Hebrew voices report can be wrong, so `SpeechRanges.swift` corrects them. The scale of their speed isn’t linear, so `SpeechEngine.swift` converts the speed on the slider.
In English, Spanish, French, Italian and Portuguese, Kokoro says “minus” in “−5” and distinguishes “p < 0.05” from “p > 0.05”. Hindi also reads the minus sign in temperatures and percentages.
With “≠”, “∞”, “∕”, “∗”, “∙” or “∣”, macOS voices lose their place for the whole passage. parry sends the spellings the voices already use, such as “!=” and “infinity”, and highlights the original signs.

Kokoro's phonemizer treats the period in “Dr. Smith” as the end of a sentence and skips ellipses and long dashes. parry keeps “Smith et al. found” together and rewrites these marks in the text it sends to Kokoro, such as “Dr Smith” and “I was, confused”. Kokoro reads English years like “in 1905” as “in nineteen oh five” and decades like “the 1960s” as “the nineteen sixties”. It reads “World War II” as “World War Two” and “King Louis XIV” as “King Louis the Fourteenth”. It also puts currencies after amounts, as in “42 million dollars”, separates the hours and minutes that some languages would read as a decimal, and spells out Mandarin dates, percentages, amounts and counted things, which Kokoro would otherwise read in English. Highlights still follow the original text. Kokoro and macOS voices skip references such as “[12]” in “It works.[12]” but read “see [12]” and “pair[1]”. macOS voices otherwise receive the original text, with a hyphen for each minus sign “−”. Both sound the same, but with the sign, the voices don’t tell which word they are at. The rules are in `SpeechPhrase.swift`, `SpeechAbbreviation.swift`, `SpeechNumber.swift` and `SpeechMandarin.swift`. Kokoro reads “3–5 days” as “3 to 5 days” and “10–15%” as “10 to 15 percent”. A hyphen works too, as in “3-5 days”. The dash or hyphen must touch both numbers. A shell argument such as “$1” is read as an amount.

Kokoro reads “at 8:00” as “at eight o’clock” in English. A time on its own could be a duration, so “8:00” stays as written.
An American Kokoro voice reads “2025-03-04” as “March fourth, twenty twenty-five”. A British one says “the fourth of March twenty twenty-five”. The highlight covers the whole date because the year comes last in speech.

Choose the voice that matches the text. The 49 Kokoro choices cover American and British English, Spanish, French, Hindi, Italian, Brazilian Portuguese and Mandarin. This build omits the model’s Japanese voices because the phonemizer reads kanji as Chinese. For other languages or more precise word highlighting, choose an installed macOS voice. Changing the interface language does not change the voice.

Outside Mandarin, Kokoro gets unit names such as “kilograms” for “kg” and “kilometres per hour” for “km/h” from macOS. In English, “35 mm film” keeps its symbol because the unit describes a noun.
In Mandarin, Kokoro reads “上午10:30” as “上午十点三十分” and “25°C” as “二十五摄氏度”. A time without a cue could be a score, so “3:45” stays as written.

In Spanish and Portuguese, Kokoro reads “n.º 5” as “número 5” and “1.º” and “2.ª” as ordinals. In Spanish it also reads “1.er” and “3.er” as “primer” and “tercer”. In Hindi it reads the decimals of amounts like “₹1,23,456.75”.

All voices pause after a heading or another short line if the next one starts with a capital letter. Its first word would have fit on the short line, so the text isn’t just wrapped there. The line that a reading starts in doesn’t count, because it can start at any word.

## Comparing speech quality

In **Reading → Quality**, use **Full precision** (the default) to avoid the rounding introduced by quantizing Kokoro's weights. **Less memory** uses the previous 8-bit model. To compare them, keep the same voice and speed, play the sample with **Listen**, switch quality and play it again. If a voice still sounds metallic, try another voice in the same language or try **Mac voices**.

The models share the same 49 voices. Each is a separate download with its own copy of them, so that either can be installed or removed alone. Full precision takes 354 MB and 8-bit 142 MB. Only the selected model loads into memory. On an M1 Pro, the helper peaked at about 250 MiB with full precision and 500 MiB with 8-bit weights. That leaves out the full-precision weights that are mapped from disk, up to 310 MiB. With them, full precision takes about 575 MiB while macOS has memory to spare. Both generate audio faster than playback after warm-up. These measurements depend on the input and hardware. They don't measure perceived quality.

The helper uses four CPU threads for full precision and two for 8-bit weights. Each model has an ONNX Runtime settings file in the app, `model.cfg` or `model.int8.cfg`. sherpa-onnx reads it at startup and exits if it is missing. For both models, idle threads sleep instead of spinning. Full precision also maps its weights from disk instead of copying or repacking them. macOS can drop mapped weights when memory is short and read them again later.

These are medians of three runs on an M1 Pro, compared with two threads and ONNX Runtime's defaults. The memory row compares the original full-precision model with the mapped one. The speeds were measured before the model was mapped, which didn't noticeably change them:

| | Defaults | parry's settings |
| --- | --- | --- |
| Full precision, cold start to first audio (91 characters) | 2.68 s | 1.79 s |
| Full precision, time per second of audio | 0.44 s | 0.28 s |
| Full precision, CPU time per second of audio | 0.87 s | 0.87 s |
| Full precision, peak memory without mapped weights | 724 MiB | 253 MiB |
| 8-bit, time per second of audio | 0.65 s | 0.66 s |
| 8-bit, CPU time per second of audio | 0.95 s | 0.79 s |

Above 1.6×, parry lets Kokoro speak at 1.6× and plays that audio faster. Asked for 2×, Kokoro would only speak about 1.85 times as fast, and less clearly.

The app prepares up to two phrases ahead and closes the helper after 20 seconds without a request, or as soon as you choose another quality or Mac voices. Stopping a reading interrupts playback immediately and terminates any in-progress inference. A reading also stops when its headphones or other output device disconnect, instead of continuing on the speakers. Neither captured text nor synthesized audio is saved to a file.

## Other local engines considered

- [NeuTTS Mini 1](https://huggingface.co/neuphonic/neutts-mini-1) offers streaming, word timings and optional Apple Neural Engine acceleration. The weights require a Hugging Face login and acceptance of a separate license, and its listed languages omit Hindi. Switching would change both the build process and language coverage.
- [MLX Audio Swift](https://github.com/Neywa-Labs/mlx-audio-swift) offers larger models such as Qwen3-TTS through [MLX](https://github.com/ml-explore/mlx), which supports Apple silicon GPUs. A new runtime and voice set would need their own offline packaging, latency and listening tests. GPU support alone doesn't predict whether a voice will sound clearer.

The comparison above used only the two Kokoro models.

## Installing the model

parry checks the downloaded files against pinned SHA-256 digests and lets the helper convert the full-precision model. On an M1 Pro, this takes about 3 seconds after the download. The conversion briefly uses 1.3 GB of memory, and until it's done, the model is on the disk twice.

## Testing the packaged helper

With a built app, run `PARRY_TEST_CONTENTS="$PWD/.build/parry.app/Contents" swift test --filter speech` from the repository root. This installs both models in `.work/speech/Kokoro/` if they aren't there yet, then checks the signed helper with them in every offered locale, speed changes, range mapping and cancellation. The tests inspect WAV bytes without routing audio to the speakers.

## Building the helper

Run `scripts/prepare-speech.sh path/to/parry.app/Contents --sources` from the repository root on Apple silicon with the macOS 27 Command Line Tools. The script checks downloaded archives and notices against pinned SHA-256 digests, writes the ONNX Runtime settings, builds the helper, signs its libraries and executable, and writes `.work/speech/parry-speech-sources.zip` for redistribution alongside the DMG. Omit `--sources` for a local development build.

The stand-alone parry-speech helper is distributed under GPL-3.0-or-later without warranty. It reads UTF-8 input from a private pipe and writes PCM WAV output, without most of the silence before the voice. See the [parry release](https://github.com/marcoienibot/parry/releases) for source archives, build instructions and the app source. The helper's linked libraries include the components below. The app contains licenses and notices in Contents/Resources/SpeechLicenses and the model license in Contents/Resources/Kokoro.

- [sherpa-onnx 1.13.8](https://github.com/k2-fsa/sherpa-onnx/tree/v1.13.8) by the sherpa-onnx contributors, Apache-2.0. To rebuild the arm64 shared libraries use the source archive's `.github/workflows/macos.yaml` instructions for the shared build with TTS. The pinned transitive sources and build options are in its `cmake` directory.
- [eSpeak NG](https://github.com/csukuangfj/espeak-ng/tree/ed530aa113046142eb5115cf2fc9157854d0ffe1) by Jonathan Duddington and contributors, GPL-3.0-or-later. Includes pronunciation data.
- [piper-phonemize](https://github.com/csukuangfj/piper-phonemize/tree/f3ff95afc03640bc1399e113e83361192a2fafb4) by Michael Hansen, MIT.
- [ONNX Runtime 1.28.2](https://github.com/microsoft/onnxruntime/tree/v1.28.2) by Microsoft, MIT.
- Kokoro by hexgrad, Apache-2.0. `model.ort` is the full-precision `model.onnx` from the sherpa-onnx project, changed on your Mac into ONNX Runtime's own format so that it can be mapped. The weights are the same, and ONNX Runtime applied its graph optimizations. Each conversion gives a file with a different checksum.
