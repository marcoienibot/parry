# Release checks

## 0.1.6

Tested build 7 on Apple silicon with macOS 27.3.1 and Swift 6.4.4.

- All 233 Swift tests passed with both integration flags enabled. They covered pausing and resuming, following the spoken word through long and moving text, selections and reference marks on web pages, years, ranges and lists in Kokoro, and replacing the app with an update. The screen test recognized text in its own window and checked the highlight's position and dismissal.
- Verified the DMG and its SHA-256 checksum. Mounted it read-only and checked the Applications shortcut, bundle metadata, executable permissions, speech resources and nested signatures. A temporary copy matched the build, launched as 0.1.6, opened Permissions in Settings and quit normally.
- The speech helper from the DMG passed offline synthesis, speed, memory and cancellation tests. All 49 voices produced non-silent 24 kHz audio in both **Full precision** and **Less memory**.
- All 53 localizations had nonempty values for the same 91 keys and matching format placeholders. The speech source ZIP and its three dependency archives passed integrity checks. The helper source, build script and speech documentation matched the checkout.

The browser tests used local fixtures. This run did not test a live browser, disconnect real headphones, install an update from GitHub, change macOS privacy settings or compare voices by ear.

## 0.1.5

Tested build 6 on Apple silicon with macOS 27.3.1 and Swift 6.4.4.

- All 155 Swift tests passed with both integration flags enabled. They covered starting at a word or line, reading across links and wrapped text, keyboard navigation in the voice picker and speech timing. The screen test recognized text in its own window and checked the highlight's position and dismissal.
- Verified the DMG and its SHA-256 checksum. Mounted it read-only and checked the Applications shortcut, bundle metadata, executable permissions, speech resources and nested signatures. A temporary copy matched the build, launched as 0.1.5, opened Permissions in Settings and quit normally.
- The speech helper from the DMG passed offline synthesis, speed and cancellation tests with both Kokoro models. All 49 voices produced non-silent 24 kHz audio in both **Full precision** and **Less memory**.
- All 53 localizations had nonempty values for the same 85 keys and matching format placeholders. The speech source ZIP and its three dependency archives passed integrity checks. The helper source, build script and speech documentation matched the checkout.

The browser tests used local fixtures. This run did not test a live browser, change macOS privacy settings or compare voices by ear.

## 0.1.4

Tested build 5 on Apple silicon with macOS 27.3.1 and Swift 6.4.4.

- All 104 Swift tests passed with both integration flags enabled. They covered voice search and previews, sentence boundaries and the instructions for adding apps. The screen test recognized text in its own window and checked the highlight. The speech tests used the packaged helper for offline synthesis and cancellation with both Kokoro models.
- Verified the DMG and its SHA-256 checksum. Mounted it read-only and checked the Applications shortcut, bundle metadata, executable permissions, speech resources and nested signatures. A temporary copy matched the build, launched as 0.1.4, opened Permissions in Settings and quit normally.
- In the copy from the DMG, all 49 Kokoro voices produced non-silent 24 kHz audio in both **Full precision** and **Less memory**. All 53 localizations had nonempty values for the same 84 keys, with matching format placeholders.
- The speech source ZIP and its three dependency archives passed integrity checks. The helper source, build script and speech documentation matched the checkout.

The per-app tests simulated permission decisions. This run did not change macOS privacy settings or compare voices by ear.

## 0.1.3

Tested build 4 on Apple silicon with macOS 27.3.1 and Swift 6.4.4.

- All 93 Swift tests passed with both integration flags enabled. The tests covered per-app permission warnings, Mac voice quality labels and suggestions, and search in Settings. The screen test recognized text in its own window and checked the highlight. The speech tests used the helper from the DMG for offline synthesis and cancellation with both Kokoro models.
- Verified the DMG and its SHA-256 checksum. Mounted it read-only and checked the Applications shortcut, bundle metadata, executable permissions, speech resources and nested signatures. A temporary copy matched the build, launched as 0.1.3, opened Settings and quit normally.
- In the copy from the DMG, all 49 Kokoro voices produced non-silent 24 kHz audio in both **Full precision** and **Less memory**. All 53 localizations contained the same 80 nonempty keys with matching format placeholders.
- The speech source ZIP and its three dependency archives passed integrity checks. The helper source, build script and speech documentation matched the checkout.

The per-app tests simulated permission decisions. This run did not change macOS privacy settings, test reading in a live browser or download a new Mac voice.

## 0.1.2

Tested build 3 on Apple silicon with macOS 27.3.1 and Swift 6.4.4.

- All 77 Swift tests passed with both integration flags enabled. The speech tests exercised offline synthesis and cancellation with both Kokoro models. The screen test recognized text in its own window and verified the highlight's position and behavior.
- Verified the DMG and its SHA-256 checksum. Mounted the image read-only and checked the app and nested signatures, bundle metadata, speech resources and Applications shortcut. A temporary copy matched the build, launched as 0.1.2, opened Settings and quit normally.
- In the copy from the DMG, all 49 voices produced non-silent 24 kHz audio in both **Full precision** and **Less memory**. All 53 bundled localizations contained the same 70 nonempty keys.
- The speech source ZIP and all three archives inside it passed integrity checks. The helper source, build script and speech documentation matched the checkout.

The page tests used a local Accessibility tree. This run did not test reading in a live browser, change the Mac's login items or compare speech quality by ear.

## 0.1.1

Tested build 2 on Apple silicon with macOS 27.3.1 and Swift 6.4.4.

- All 52 Swift tests passed with both integration flags enabled. They covered reading through wraps and blank lines, selection priority, Settings navigation and sample playback, voice grouping, highlight opacity, speech cancellation and offline synthesis. The screen test recognized text in its own window and checked the overlay's position and behavior.
- All 49 bundled voices returned non-silent 24 kHz audio. All 53 interface localizations contained the same 49 nonempty keys.
- Verified the DMG and its SHA-256 checksum, mounted it read-only and checked the app and nested signatures. The installed copy matched the build and launched as 0.1.1. The speech source ZIP passed its integrity check.
- In the installed app, filtered Settings to Permissions and followed the Listen link. The search cleared, Voice appeared and the Kokoro menu showed eight language and region groups.

This run did not repeat the live TextEdit playback test or test reading in browsers. The screen test used a controlled window, so it does not establish OCR playback in other apps.

## 0.1.0

Tested on macOS 27.3.1 with an M1 Pro and 16 GB of memory.

| Area | Result |
| --- | --- |
| Swift test suite | 40 tests passed with both optional integration flags on. |
| Text and geometry | Exercised real AppKit text selection and word bounds, soft wraps, UTF-16 offsets, truncated geometry, protected-content checks, cancelled lookups and multiple display origins. |
| TextEdit | Launched a copy from the verified DMG with Accessibility limited to TextEdit and Screen Recording enabled. With hover on, selected “the words that I select” in a longer sentence. Heard exactly the five selected words. |
| OCR and overlay | Recognized a line in a controlled ScreenCaptureKit window with Vision and verified marker coordinates, click-through behavior and dismissal. Repeated the isolated test three times. In a separate two-process check, the production screen crop recognized a test sentence and returned seven word boxes on each of six attempts. |
| Settings | Inspected General, Voice, Highlight and Permissions using computer use. Checked search, invalid and valid shortcuts, reset, hover, provider switching, speed, line and word preview, fill, underline, swatches and persistence. |
| Speech | Heard Heart and Samantha read the English sample. Heard Sara read only “pappagallo verde” from a longer selection example. Verified the sample's keyboard start and stop and its dwell trigger. Checked that every bundled voice returned non-silent PCM audio. |
| Languages | All 53 tables have the same 49 nonempty keys. Verified the Arabic sidebar and controls mirror on a left-to-right system. |

### Resource observations

The app is event-driven. It waits for the pointer to settle before looking up text. In a release build, idle samples with settings open showed 0.0% CPU and roughly 80–115 MiB resident memory. The separate Kokoro process reached approximately 396 MiB resident memory during the all-voices check. It exited after the idle timeout. These are sample measurements, not guaranteed limits.

On this Mac a two-thread speech run for three short phrases took 5.25 seconds of elapsed time and 7.91 seconds of user CPU. Three threads took 5.00 seconds and 10.16 seconds of user CPU. The release uses two threads. The smaller, quantized model also reduced resident memory compared with full precision.

The first screen recognition can be slow while macOS compiles its Vision models. We observed a delay of tens of seconds in a cold process. Once cached, three consecutive captures and recognitions took 0.71 seconds in total.

During the TextEdit selection test, the speech helper reached about 269 MiB resident memory in half-second samples. It stopped using CPU after synthesis and exited about 20 seconds later.

### Limits of this run

App-directed test keystrokes did not activate the global shortcut from TextEdit. The cross-app speech check used hover. The test did not establish the position of the floating marker over TextEdit, speech for an unselected line, or OCR playback from an image embedded in the document. The separate OCR checks exercised the production crop and Vision recognition directly. Browser and secure-field behavior still need live testing. Translation coverage is automated and does not include native-speaker review for every language.
