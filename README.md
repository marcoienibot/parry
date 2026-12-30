# parry

<img src="Resources/Parrot.svg" alt="parry" width="160" align="right">

Select text or point to a word, then press **⌥⌘R**. parry reads the selection aloud or starts at that word and continues to the end of the article, or of the text the app shares. It highlights the words as it goes. Press the shortcut again to stop. If there's nothing to read, a short message appears beside the pointer.

parry lives in the menu bar on Apple silicon Macs running macOS 27 or later. It reads with your Mac’s voices, offline from the first launch. If you prefer the open-weight [Kokoro](https://huggingface.co/hexgrad/Kokoro-82M) speech model, you can [download it in Settings](#use-kokoro). There's no account or API key.

## Install

### With curl

Quit parry if it’s running, then paste this into Terminal. It downloads the latest release, checks the disk image’s SHA-256 checksum and verifies the app’s signature before installing it in Applications. If you already have parry there, it moves the old copy to the Trash.

```sh
(
  set -eo pipefail
  fail() { echo "Install failed. $*" >&2; exit 1; }
  test -w /Applications || fail "Cannot write to /Applications."
  work=$(mktemp -d)
  trap 'rm -rf "$work"' EXIT
  trap 'exit 130' INT
  cd "$work"
  releases=https://github.com/marcoienibot/parry/releases
  latest=$(curl -fsSLI -o /dev/null -w '%{url_effective}' "$releases/latest")
  tag=${latest##*/}
  file=parry-${tag#v}.dmg
  url=$releases/download/$tag/$file
  curl -fL --fail-early -O "$url" -O "$url.sha256"
  shasum -a 256 "$file" | cmp -s - "$file.sha256" || fail "SHA-256 checksum mismatch for $file."
  diskutil image attach --readOnly --nobrowse --mountPoint "$work/disk" "$file"
  trap 'diskutil eject "$work/disk" && rm -rf "$work"' EXIT
  ditto disk/parry.app parry.app
  codesign --verify --deep --strict parry.app
  test -x parry.app/Contents/MacOS/parry || fail "Missing or non-executable parry binary."
  helper=parry.app/Contents/Helpers/parry-speech
  test ! -e "$helper" || test -x "$helper" || fail "Non-executable speech helper."
  app=/Applications/parry.app
  if [ -e "$app" ]; then
    test "$(plutil -extract CFBundleIdentifier raw -o - "$app/Contents/Info.plist")" = com.marcoienibot.parry ||
      fail "Unexpected bundle identifier at $app."
    /usr/bin/trash -s "$app"
  fi
  mv parry.app /Applications/
  echo "Installed parry $tag in /Applications."
)
```

If you can’t write to `/Applications`, use the disk image below.

### From the disk image

1. Download [parry-0.1.6.dmg](https://github.com/marcoienibot/parry/releases/download/v0.1.6/parry-0.1.6.dmg) from [GitHub Releases](https://github.com/marcoienibot/parry/releases/latest).
2. Open the disk image, drag **parry** into **Applications** and eject the image.

To check a download in Terminal, save both the DMG and its [checksum](https://github.com/marcoienibot/parry/releases/download/v0.1.6/parry-0.1.6.dmg.sha256) in Downloads, then run

```sh
cd ~/Downloads && shasum -a 256 -c parry-0.1.6.dmg.sha256
```

### Open parry

Open **parry** from **Applications**. If another copy is running, parry asks it to quit.

This build is ad-hoc signed and hasn't been notarized by Apple. If macOS can't verify the developer, choose **Done**. If you've verified the download and trust it, open **System Settings → Privacy & Security**, find the message for parry and choose **Open Anyway**. [Apple explains the warning and how to review it](https://support.apple.com/en-us/102445).

To remove parry, quit and move the app to the Trash. If you downloaded Kokoro, also delete the folder `~/Library/Application Support/com.marcoienibot.parry`. You can remove parry from your Mac’s privacy permissions as well.

The guide below covers [builds from the current source](docs/development.md). If you installed version 0.1.6, follow the [v0.1.6 guide](https://github.com/marcoienibot/parry/blob/v0.1.6/README.md).

## First reading

The first time you open parry, a short introduction takes you through three steps:

1. **Choose a voice.** Select a voice for the language that you read most and click **Listen**. parry suggests a [Premium voice](#find-a-more-natural-mac-voice). You can also download [Kokoro](#use-kokoro) here.
2. **Allow reading in other apps.** Give parry access to the apps you want it to read from, as described below. Screen recording is optional.
3. **Try it.** Select a few words in the sample or point to one, then press **⌥⌘R**. This works without any permission. You can change the shortcut and turn on **Read on hover** here too.

You can skip a step or close the window at any time. If you quit parry before the end, for example because macOS asks you to reopen it, it continues at the same step. To see the introduction again, click the parrot in the menu bar and choose **Settings… → General → Show Introduction**.

To start parry when you sign in, turn on **General → Launch at login** in the installed app. It starts off. If macOS asks for approval, follow the link to Login Items in System Settings.

### Allow reading in other apps

1. In the introduction or in **Settings → Permissions**, click **Open System Settings** under **Accessibility**. This requests access and opens the privacy pane even if macOS skips the prompt.
2. On [macOS 27.3](https://developer.apple.com/documentation/macos-release-notes/macos-27_3-release-notes), this opens **Privacy & Security → System & App Protection Override**. Click **+** and pick **parry** under **Recently Requested**. If it’s missing, use **Choose App…** and select the installed copy.
3. Click **Choose Apps** to limit access. Use **+** to select the app you want to read, such as TextEdit. Click **Add** and authenticate if prompted. The separate **Override System Protections** option grants control over your entire Mac. The introduction shows **Allowed** as soon as parry can read from an app.
4. For text in images, optionally click **Open System Settings** under **Screen recording**, then enable parry. Recognition runs on your Mac. Relaunch parry if prompted.

After you replace the app, macOS may no longer let it read, although parry is still in the list. Then select parry there, click **−** and add it again.

### Add Safari or another app

If you used **Choose Apps**, add each app you want parry to read from. On macOS 27.3 or later, press **⌥⌘R** or click the play button in the parrot menu with Safari in front. If parry needs permission, it opens **Permissions** and names Safari. With **Read on hover**, Safari keeps focus. Click the warning in the parrot menu to open **Permissions**.

Click **Open System Settings** under **Accessibility**. If Safari is set to **Ask First**, approve temporary access when macOS prompts you. To check the setting, click the [Info button ⓘ next to parry](https://support.apple.com/en-us/149699) in **System & App Protection Override**. If Safari is missing, click **+** to add it. Choose when parry can access Safari, click **Done**, then return to Safari and try again.

### Try it

- In a text editor, select a few words and press **⌥⌘R**. When the app shares the selection, parry reads only those words, wherever the pointer is. Clear the selection and point to a word to read from there through wrapped lines, line breaks and blank lines.
- **General → Start reading from** defaults to **Word**. Choose **Line** to start at the beginning of the line under the pointer. If parry can only locate the line, it starts there.
- The play button in the parrot menu reads the selection, because opening the menu moves the pointer off your text.
- While parry reads, a banner near the bottom of the screen lets you pause, go back or on by a sentence, change the speed and stop. Drag it to another place, or drag an edge or corner to resize it. parry remembers both for each display. The banner changes the speed of the current reading only. If you don’t want the banner, turn off **General → Show controls while reading**.
- The parrot menu also moves by a sentence and changes the speed, with or without the banner. While the menu is open, you can press **⌘[**, **⌘]**, **⌘-** and **⌘+** for that.
- To take a break, click the pause button in the banner or in the parrot menu. The play button then goes on from the same place, and the stop button ends the reading. With the menu open, you can also press **⌘P** and **⌘S**. If you press the shortcut instead, parry starts a new reading. parry also pauses when your Mac goes to sleep or you switch to another user, but not when you just lock the screen. If you listened with headphones that aren’t connected again when you go on, the reading ends.
- Play/pause, next and previous on your keyboard, on headphones and in Control Center work too: they pause the reading or move by a sentence. If music is playing, it goes on, also when you pause the reading, and gets the keys back when the reading ends. parry keeps them during a pause, until you play something else or stop the reading. A reading that hover started only takes the keys once you go on after a pause or use another button of the banner. Control Center and the lock screen show the name parry, never the text.
- To read without pressing keys, turn on **Read on hover** in **General** or in the menu bar. Rest the pointer on a word to start reading from there, or from the beginning of its line if you chose **Line** above. Moving along the same line doesn’t start over. Rest on a different line to restart there. Once you pause a reading or use the banner, it goes on until it ends or you stop it, even if you move to another line. You can adjust the delay.
- To change the shortcut, click the displayed keys in **General** and press your combination. Use a letter or number with Command, Option or Control. Shortcuts used by parry’s menus, such as **⌘C** or **⌘F**, are unavailable for new recordings. Press Escape to cancel.

## Check for updates

Choose **General → Check for Updates…** to compare your version with the latest public release on GitHub. parry only checks when you ask and sends no reading content or settings. General also links to the source code.

If an update is available, choose **Install and Relaunch**. parry downloads the version shown, checks the disk image’s SHA-256 checksum and the app’s ad-hoc signature, then replaces the running copy and reopens it. You can close Settings while it downloads. Relaunching stops any reading in progress. macOS may ask you to grant permissions again.

These checks detect corruption. The checksum and download come from the same GitHub release, so parry trusts whoever has access to publish releases and doesn’t independently verify the publisher.

If parry can’t replace the running copy, choose **Open Releases Page** to [install from the disk image](#from-the-disk-image) or quit parry and [run the curl command again](#with-curl).

## Make it yours

To undo your changes, choose **General → Restore Defaults** and confirm. This resets reading, voice, shortcut, highlight and banner preferences and turns off Launch at login. Your macOS permissions stay unchanged, and a downloaded Kokoro stays on your Mac. If macOS rejects the default shortcut, parry keeps your previous setting and shows a warning.

**Reading → Voice** starts with **Mac voices**, the installed voices that macOS makes available to parry. It starts with a voice for the first of your Mac’s preferred languages that has one, or else an English voice. Choose [**Kokoro**](#use-kokoro) for 49 more voices covering American and British English, French, Spanish, Italian, Brazilian Portuguese, Hindi and Mandarin.

Click the current voice and choose a language and region from the dropdown next to **Search**. Kokoro voices are listed alphabetically, with **Default** beside the one that parry starts with. That’s a voice for the first of your Mac’s preferred languages that Kokoro speaks, such as Sara for Italian, or else Heart, in US English. It’s also Heart for other kinds of English. Search for `Default` in that language to find it. Mac voices appear alphabetically within **Premium**, **Enhanced** and **Basic** sections, followed by **Novelty** voices. Search by name or combine a name with a tier, such as `Ava Premium`.

Click the play button next to a voice to hear a sample at your reading speed without changing your selection. Click the name to use that voice, or press Return when your search has one result. From the keyboard, press Down to move into the list, Space to hear the highlighted voice and Return to use it. parry remembers a separate voice per provider. Until you choose a Mac voice, parry uses the best one installed for your Mac’s language and region, unless you picked a different **System voice** in macOS. The speed slider runs from 0.6× to 1.6×. You can move it during a reading. Closing Settings doesn’t stop a reading in another app.

### Read in more than one language

Your voice reads the languages that it speaks. If a text is clearly in another one, parry reads it with a voice for that language, and your choice in **Reading** stays the same. With **Kokoro**, that’s a Kokoro voice if there is one, or else a Mac voice. With **Mac voices**, it’s always a Mac voice. parry never downloads one for this. If no installed voice speaks the language, your own voice reads.

To change the voice for another language, select it in **Reading**, also while such a text is being read. parry remembers a voice for each language, so texts in your usual language keep the one you had before. Short texts are read by the voice you selected last, so select your usual one again at the end.

parry looks at the first 1,000 characters, so a text in two languages is read in the one it starts with. Short texts, lists of names, code and texts that mix languages from the start usually keep your voice, and so does another accent or script, such as British English or traditional Chinese. If you select a text, one word is enough when its letters tell the language, such as こんにちは or 안녕하세요. Chinese characters alone don’t, because Chinese and Japanese share them. macOS doesn’t recognize every language. It takes Galician for Portuguese, Occitan for Catalan and Filipino for Indonesian, but parry notices that in most texts and keeps your voice. If your voice speaks a language that macOS doesn’t recognize, such as Slovenian, parry always keeps it.

### Find a more natural Mac voice

If your voice says **Basic**, try **Premium** first. It’s [Apple’s highest quality tier](https://developer.apple.com/documentation/avfaudio/avspeechsynthesisvoicequality). Try **Enhanced** if Premium isn’t offered for your language or accent. You can compare voices with **Listen** at your usual reading speed.

1. In **Reading → Mac voices**, choose **Open System Settings**. If the instructions are collapsed, click the row below the current voice first.
2. In **Accessibility → Read & Speak**, click ⓘ beside **System voice**. Choose your language and use the play button to preview a voice. Click its name to download it. Downloads can take hundreds of megabytes.
3. When the [download finishes](https://support.apple.com/guide/mac-help/mchlp2290/27/mac/27), return to parry. If you never chose a Mac voice and the new one is better, parry already uses it. Otherwise, select it in the picker or use the suggested voice button. You can leave your system voice unchanged.

**Why don’t I see Siri voices?** [macOS doesn't let third-party apps use Siri voices](https://developer.apple.com/videos/play/wwdc2020/10022/?time=192). Choose another voice in your language and click **Listen** to try it.

### Use Kokoro

1. In **Reading**, set **Provider** to **Kokoro**.
2. Keep **Quality** on **Full precision** (354 MB) or choose the 8-bit model with **Less memory** (142 MB). Each is a separate download.
3. Click **Download**. You can close Settings while parry downloads and installs it. If you quit parry, start again.

Kokoro comes from the sherpa-onnx project [on Hugging Face](https://huggingface.co/csukuangfj/kokoro-multi-lang-v1_0). parry checks it against SHA-256 checksums that are part of the app, and keeps it in `~/Library/Application Support/com.marcoienibot.parry`. After that it works offline, also after you update parry. Until then, parry reads with the Mac voice you picked earlier, or else with one for the language of your Kokoro voice. To free the space, click **Remove**, once for each quality that you downloaded.

Kokoro used to be part of the app. After the update, parry opens **Reading** once, where you can download it. If macOS asks for access again, **Permissions** opens first, and **Reading** the next time you start parry. If you had changed how parry reads, such as the voice, the speed or the highlight, your choice stays: Kokoro with your voice and quality, or **Mac voices**. If you never picked a Kokoro voice, that’s Heart, as before. Otherwise parry now uses **Mac voices**.

Use **Listen** to compare the same voice at the same speed in both qualities. See [speech quality and memory use](docs/speech.md#comparing-speech-quality).

### Other settings

**Reading → Highlight** follows one word or the current line. The sample above the settings shows each change. Choose a fill, outline or underline and adjust its color and opacity. The fill stays translucent, so it has its own opacity. The marker lets clicks through. While it follows a reading in another app, the display stays on. Set **Follow** to **Off** to listen without highlighting and let the display turn off as usual.

With **Increase contrast** in the Accessibility settings of macOS, the marker also gets a black and white edge.

When a reading gets past the end of the window, parry scrolls to the next words, if the app allows it. Web pages and simple text editors do. If you scroll, type or select something at that moment, parry waits until you can see the spoken word again. While hover reads, it only scrolls after you paused or used the banner.

**Language** follows your Mac. To use a different interface language, go to **System Settings → General → Language & Region → Applications** and add parry. The 53 interface localizations cover 51 languages. Voice support depends on the provider.

## Compare with macOS Read & Speak

macOS can also read text aloud. Try both and keep the one that suits you.

| | parry | macOS Read & Speak |
| --- | --- | --- |
| **Start** | Point to a word or select text, then press **⌥⌘R**. | Select text, then press **⌥Esc**. |
| **Without a selection** | Starts at the word or line you point to and continues from there. | [Reads the text items in the current window](https://support.apple.com/guide/mac-help/mh27448/mac). |
| **Without a shortcut** | **Read on hover** starts at the word or line under the pointer. | [**Speak item under the pointer**](https://support.apple.com/guide/mac-help/spch638/mac) says what the pointer is over. |
| **Highlight** | Current word or line, as a fill, outline or underline. | Words, sentences or both, each in its own color. Sentences can be underlined. Chrome didn't show it when we tried. |
| **Controls** | Pause, change speed or move by sentence with the banner on the screen. Stop with the shortcut. | Pause, change speed or move by sentence with the on-screen controller. |
| **Voices** | Installed Mac voices, except Siri voices, and Kokoro as an optional download. | Mac voices, including [Siri voices](https://developer.apple.com/videos/play/wwdc2020/10022/?time=192). |
| **Permissions** | Accessibility, plus Screen Recording to read text in images. | None. |

To set up Read & Speak:

1. Open **System Settings → Accessibility → Read & Speak** and turn on **Speak selection**.
2. Click ⓘ beside it to choose what **Highlight content** marks and when the controller appears.
3. Select some text and press **⌥Esc**. Press it again to stop.

## What to expect

- Text, image regions and synthesized speech stay on this Mac. parry only uses the internet when you check for updates or download Kokoro. It doesn't copy the selection to your clipboard or save a reading history. The optional OCR path captures a narrow strip around the pointer on demand. It can include adjacent lines. No continuous video is recorded.
- A reading stays within the text field or document the app shares. On accessible pages, parry continues into later paragraphs, skipping controls, protected content, embedded documents and superscript references such as “[1]”. If you start in text that you can edit, such as a comment you’re writing, the reading ends with that text. If an image, a control or highlighted text interrupts a line, reading can start after it. Very large, slow or partially loaded pages may stop early.
- The first time you point at web text in Chrome, allow about two seconds for Chrome to share line positions, or longer on a very large page. If those positions are missing, parry requests more detailed accessibility data for the browser. Chrome may keep this mode active until you quit it, which can increase memory and CPU use. parry treats Brave, Edge, Vivaldi and many apps made with Electron in the same way if they're in an Applications folder, but so far only Chrome has been tested. After that request, an app made with Electron acts as if you used a screen reader until you quit it, so there parry only sends it when you use the shortcut or the parrot menu, never on hover. In the ChatGPT app, it also sends it on hover. In VS Code and editors based on it, parry requests nothing, because they change how they work. parry reads a selection right away, but the first time its highlight can also need about two seconds to appear. A very long selection only has a highlight in its first part.
- If the app only shares a single line, or parry uses OCR, reading stops at the end of that line. OCR can't reliably identify selections. Keep hover off when working with private material.
- Kokoro's word timing is estimated within each phrase. Mac voices provide speech ranges directly. The highlight looks for each word as it's spoken and follows text that scrolls or moves. It hides when parry can't find the word on the screen, for example because it scrolled away or another window covers it. After an edit, the voice keeps reading the original text. The highlight can pick up again where parry finds the words around it in just one place. After Page Down or a tab switch, the highlight can stay over other text for a moment, or while paused, until you click, scroll or resume. Apps that answer slowly may show less of it. If a part of a line changed or one of its ends is hidden, parry marks only the word. When only a line's position is available, parry marks that line. Clicking or scrolling stops hover playback, except on the banner or after you used one of its buttons or paused. If a click stops a line that hover was reading, the line stays quiet until the pointer leaves it. Hover still reads words you select there. The same goes for text behind the banner once the banner hides. If you started with the shortcut, a click, a scroll, a switch to another app or Space or a change of displays hides the highlight for a moment while speech continues. In text from an image, it stays hidden after that.
- Allow time for the voice to warm up on its first reading. If it doesn’t start soon after the shortcut, **Reading…** appears beside the pointer until it does. The first use of image recognition can also take longer while macOS prepares Vision. parry loads Kokoro on demand and releases it after 20 seconds without a shortcut or a synthesis request.

See [building and testing](docs/development.md), [local speech and third-party notices](docs/speech.md), [release checks](docs/qa.md) and the [implementation plan](PLAN.md).
