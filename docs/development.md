# Build and test parry

Use Apple silicon, Swift 6.4 and the macOS 27.3 SDK or later for the per-app Accessibility API. The Command Line Tools are sufficient. The built app runs on macOS 27 or later. All commands run from the repository root.

## Build

```sh
scripts/build-app.sh
open .build/parry.app
```

The first build needs internet access to download the model, native speech runtime, header and license notices. Pinned checksums are verified on each build. Downloads are cached under `.work/speech/`. The built app contains the model, all selectable Kokoro voices, language data and licenses. You can use it offline. A bare `swift run` does not assemble these resources.

The AppKit menu bar app owns the shortcut, pointer monitors and floating panels. SwiftUI presents the settings. ParryCore maps Accessibility and Vision results to screen rectangles, then maps speech callbacks to the same UTF-16 offsets. The native speech helper accepts length-delimited input on a private pipe. Phrase generation runs on a serial queue with up to two phrases of lookahead. The audio of the last eight phrases is kept during a reading, so moving to a sentence nearby doesn't have to wait for it.

For pages that expose paragraphs separately, capture starts at the pointed text element and follows subsequent siblings up to the nearest document. A text that can be edited is a control for the text around it, but a reading that starts inside stays there. If a link, a date or a style splits the line, it then finds the rest of that line, through at most 12 elements in each direction. This search stops after 100 ms. The reader checks roles and protection before requesting text. It limits traversal to 750 ms or 16,384 elements. It can walk up 256 ancestors and descend 96 levels into a later subtree. If a branch is too deep, capture skips the rest of that branch and continues with its siblings. The page tests use the test process’s own Accessibility tree and require no permission to read other apps.

Chrome shares the text of a selection, but not where it is, and it joins paragraphs without a space. Capture walks from the element at the start of the selection and asks Chrome what each element shows and what comes before it. Both have to match the selection letter for letter. Capture only adds a break where Chrome says that a paragraph ends, never inside a sentence, and the space that a wrap hides at the start of a text. After a missing answer, at a protected element or after 750 ms, the rest is read as Chrome joined it, without a highlight. In a long article, that can be after about half of the text. Anything that the elements don't show, such as a bullet or the name of a button, is still read, but without a highlight.

In a text field, Chrome says that the pointer is always at the first letter and that a wrapped paragraph is a single line. Capture finds the pointed row by the positions of its letters instead.

Capture only measures the pointed line. A passage remembers which element each part of its text came from, and `CapturePosition.swift` asks that element where a word is when it's spoken, then again every 250 ms. A lookup goes through these checks:

1. Neither the element nor a parent protects its content. The parents are checked again after each click, scroll or app switch and within a second, together with the line that parry remembers for each element. A lookup that takes longer than that stops without a marker.
2. The text around the word is still in its old place. Text that an edit moved within its element gets no marker, but text can be added at the end. Chrome answers with a length of 0, so the length doesn't count. A wrap can hide the space at the start of an element. Chrome leaves it out of the positions, so parry measures one letter earlier there.
3. The window at the center of the word belongs to the app being read. The window server knows the owner, so parry never asks another app.
4. A hit test at the center of the word finds the element. This covers scrolling, tabs and Spaces. The marker lets clicks through, so a hit test never finds it. With **Follow** set to **Line**, the text of each part of the line, both ends of the spoken part and the far end of the others are checked too. At their near end, parry only checks that the same window is on top. If one changed or is hidden, parry marks only the word. Chrome’s first answer is an estimate, so parry asks again for the word. At the ends of a line and in the rest of a word that a style splits, another element of the same line counts too if the point is inside the frame of the text’s own element.

parry looks for one word at a time, then for the latest one. It waits twice as long as the app took to answer before asking again. A marker that isn't confirmed within 500 ms disappears. Text from an image has no element to ask, so it's measured before reading. The sample in Settings draws its own marker.

## Verify

```sh
swift test --no-parallel
PARRY_TEST_CONTENTS="$PWD/.build/parry.app/Contents" swift test --no-parallel
python3 scripts/check-voices.py
```

Some tests check timing, such as the hover delay or the 300 ms that capture allows for measuring text, and can fail when all tests run at once. Use `--no-parallel` to run them one at a time. GitHub Actions runs the first command on pull requests and pushes to `main`. That command needs no model downloads.

Setting `PARRY_TEST_CONTENTS` adds helper cancellation and real inference in eight speech locales. The Python check uses only the standard library and exercises all 49 bundled voices with both full-precision and 8-bit weights. It checks WAV format, length and signal without playing or saving the speech.

The raster test runs Vision on an image drawn in memory and needs no Screen Recording permission. GitHub Actions sets `PARRY_TEST_PROBE_VISION=1` to first run a standalone Vision request on the same fixture. Swift Testing skips only this integration test if that request returns `TextRecognition.CRImageReaderError` code 9, the error observed on the GitHub-hosted `xcode-27` runner. Empty results, other errors and failures in Parry still fail the test. The geometry tests always run.

For an additional integration test, run the following from a terminal that already has Screen Recording permission on a logged-in desktop. It captures the test process's own window through ScreenCaptureKit, checks its text with Vision and verifies the floating panel's position and behavior.

```sh
PARRY_SCREEN_TEST=1 PARRY_TEST_CONTENTS="$PWD/.build/parry.app/Contents" swift test --no-parallel
```

## Manual checks

1. Open Settings from the parrot. Change the shortcut, cancel a recording with Escape, then restore the default. With VoiceOver, check that starting a recording, pressing two invalid keys in a row and choosing a taken shortcut are each announced once. Check search, narrow windows and the system appearance. Test an Arabic per-app language with an English system.
2. In Reading, listen to Heart, Sara and an installed Mac voice. Switch Kokoro from Full precision to Less memory during playback. Check that speech stops, then play the same sample again. Switch to Mac voices and back and verify the quality choice persists. Move the speed slider during a reading with each provider and check that the voice and the highlight follow it. Start a reading in TextEdit, open Settings, move the slider and press ⌘W. Check that the reading continues at the new speed. Close Settings while the sample or a voice preview plays and check that it stops. Disconnect headphones during a reading with each provider and check that it stops. Disconnect them while one is paused and check that the play button starts nothing. Start another, choose a different output while they stay connected and check that it continues. Select two words in the sample and confirm only those words are spoken. Check the shortcut twice in quick succession. With each provider, click the pause button in the parrot menu inside a word, between two sentences and right after pressing the shortcut. Check that speech stops at once, a pause symbol replaces the waveform and the highlight stays. Wait 30 seconds, move the speed slider and click the play button. Check that no word is missing and the new speed applies. Pause again and check that the stop button ends the reading and that the shortcut starts a new one. After 20 seconds without a reading, press the shortcut over text in another app. Check that **Reading…** appears beside the pointer after a moment and disappears when the voice starts.
3. Under Highlight in Reading, check word, line and off, then switch between fill, outline and underline. In the smallest window, scroll to the end and check that the sample above the settings shows each change. Check swatches, the custom color well and opacity. With **Follow** set to **Off**, check that these controls stay visible but disabled, and that an open color panel closes. Quit and reopen to check persistence.
4. With Accessibility enabled, open a text editor. Select part of a line, point to a different line and invoke the shortcut. Confirm only the selection is read. Clear the selection and point to a word in the middle of a line. Check that the shortcut and hover start there by default and at the beginning of that line with **General → Start reading from → Line**. Check that speech continues through wraps and blank lines to the end of the document. Test hover delay, jitter and repeated movement along the same line. Click while hover is reading a line and check that the line stays quiet until the pointer leaves it. Repeat, dragging to select a few words on the line, and check that hover reads them. Pause a hover reading, click in another app and move the pointer over other text. Check that nothing is read until you click the play button. Read a text longer than the window and scroll along with it. Check that the marker stays on the spoken word to the end. Click, scroll with the mouse and with Page Down, switch tabs, apps and Spaces, cover the text with another window and drag its window by the title bar. Check that the marker leaves other text within half a second and comes back with the spoken word. Pause, scroll, drag the window and switch apps and Spaces. Check that the marker follows its word and is never left over other text. With **Follow** set to **Line**, cover the end of a line and check that only the word is marked. Confirm a password field is silent. Click the play button in the parrot menu with text selected, then with nothing selected and the button over other text. Check that it reads the selection, then shows **No text found**. Repeat with a browser and an app that uses Electron.
5. On a web page with several paragraphs, links and form fields, start halfway through a wrapped paragraph. Confirm that speech continues into later paragraphs in reading order and skips form controls. Select from the middle of a sentence to the next paragraph, across a link. Verify that the selection still takes priority, that parry pauses between the paragraphs and that the highlight stays inside the selection, also with **Follow** set to **Line**. Check the last paragraph separately. Check that speech runs on through bold words and links, also further down than the page shows, and pauses between paragraphs, list items and table cells.
6. With Screen Recording enabled, point to a rasterized paragraph. Verify the correct line on each display. Disable screen access again and check that accessible selections still work.
7. In Activity Monitor, look for a single parry-speech process during Kokoro playback. After 20 seconds without a synthesis request the helper should exit, also while a reading is paused. A paused parry should use no CPU. The shortcut also starts it while looking for text. Press it over a blank area and check that the helper exits 20 seconds later. Read again, then switch **Quality** or choose **Mac voices** and check that the helper exits right away and only starts again with the next Kokoro reading. With hover off, parry should remain idle between interactions.
8. With permissions off, press the shortcut in Permissions and check for the Accessibility reminder beside the pointer. Click Open System Settings under Accessibility and Screen recording in turn. Check that each opens its own privacy pane, including on a second attempt after dismissing the prompt. After granting access, return to parry and check for Allowed under Screen recording. Accessibility should show Allowed only when parry has access to all apps. With access granted, press the shortcut in General and check for “No text found”. Relaunch if prompted.
9. Change the shortcut, hover, voice and highlight settings. In General, choose Restore Defaults and cancel. Check that the changes remain. Repeat and confirm, then reopen parry and verify the default settings and shortcut. Confirm macOS permissions stayed unchanged.
10. Open the parrot menu when parry is ready, reading and paused. Check that the button under the pointer is highlighted and that its tooltip and VoiceOver label say what it does. Click each button and try **⌘P** and **⌘S**. Press on the parrot, drag to a button and let go. Check that a click beside the buttons does nothing. Repeat in light and dark, with Increase Contrast and in Arabic. With the shortcut taken by another app, check that the message opens Settings and that **Read now** is below it.
11. Start a reading with the shortcut and use the banner. With each provider, go on and back by a sentence, also several times fast and while paused. Check that parry reads only the last sentence you chose and that the highlight follows. Change the speed and check that the slider in Settings stays where it is, moving it replaces the banner’s speed and the next reading starts at the speed from Settings. Press a button and drag, and check that the banner moves without clicking. Resize it from each edge and corner. Check that the app you read keeps the keyboard focus, that the banner stays above full-screen apps and on every Space, and that it comes back to its place for the next reading. With hover on, rest the pointer on the banner and check that the reading goes on, and that parry doesn’t read the text behind it once you press Stop. Pause on a word behind the banner, wait ten seconds, drag the banner away and check that the highlight comes back. With two displays, unplug the one with the banner and check that it moves to the other. Turn off **Show controls while reading** during a reading and on again. Repeat in light and dark, with Increase Contrast, with VoiceOver and in Arabic.

### First launch

Quit parry and run `defaults delete com.marcoienibot.parry introduced; defaults delete com.marcoienibot.parry onboarding` before each launch that should show the introduction from the start.

1. Open parry. Check that the introduction opens at **Choose a voice** and that nothing plays until you click **Listen**. Choose a voice, switch to **Mac voices** and check the advice about Premium voices. Go through all steps in Arabic and in light and dark, with Return and ⌘[. Return does nothing on **Skip**, so that nobody skips the permission by accident. With VoiceOver, check that it says the number and title of the step when the window opens and after each change.
2. Without access, check that the second step offers **Skip**. Click **Open System Settings** under **Accessibility** and allow one app. Without clicking the introduction, check that it shows **Allowed** and **Continue** within a second or two.
3. Turn on Screen Recording from the same step and let macOS reopen parry. Check that the introduction continues there. Repeat by quitting parry from the menu.
4. In the last step, press the shortcut over a word, then with words selected. Check that **It works!** appears with the first word of each try and that Return closes the window, also after a click on the sample. With VoiceOver, check that it says so once, after the reading, but not after a reading in another app.
5. Start parry while another app holds its shortcut exclusively. Choose the **Shortcut unavailable** warning in the parrot menu and check that the last step comes forward, shows the warning and lets you record another shortcut.
6. Close the introduction at each step and open parry again. Without access, **Permissions** should open instead. With access, no window should open. Check the same with `introduced` set and no other settings, as after an update from an older version.
7. With the introduction open, press the shortcut over text in an app without access. Check that the second step comes forward and names the app. Choose **Settings…** in the parrot menu and check that Settings replaces the introduction, also with the list of voices open. Click **Show Introduction** in General and check that it replaces Settings. Close it and check that typing returns to the previous app.

### Reading in Chrome

Use a fresh Chrome process with normal accessibility settings. Give parry Accessibility access to Chrome and leave Screen Recording off. Inspecting the page with another accessibility tool can change the result by enabling detailed text positions before the first read.

1. Open a page with a paragraph that wraps onto several lines and another paragraph below it. With **Start reading from** set to **Word**, point to a word on the second line without selecting text and press the shortcut once. Allow a few seconds. Check that the first spoken word is the one you pointed to, the marker covers the correct word and speech continues into the next paragraph. Repeat with line highlighting and with highlighting off. Then point to the first line of another paragraph with a link further down, and check that the first press reads it.
2. Restart Chrome. Select part of a line, point at the toolbar and press the shortcut. Check that only the selection is read. Repeat with the pointer on another line. Clear it and read the pointed line again.
3. Restart Chrome. Cancel the first read while waiting for positions, then try again. With hover on, move to a different line during the wait. Only the final request should speak. Restart Chrome again, press the shortcut and switch to another tab right away. Check that nothing is read. Check that a blank margin and a focused password field remain silent.
4. Open a Wikipedia article. Check that superscript references such as “[1]” are skipped without a pause and that a reading started on one begins with the text after it. With hover on, move along the line across a reference and check that the line isn’t read again.

Chrome can expose the scroll area before its web document. Accessing the application role requests the document. On a large page this can take a few seconds, and Chrome can miss or refuse a request in the meantime. For static web text without usable glyph bounds, parry requests `AXEnhancedUserInterface`. [Chrome delays activation for two seconds after the last request](https://github.com/chromium/chromium/blob/159.0.8154.113/chrome/browser/chrome_browser_application_mac.mm#L399-L470), so overlapping reads share the same wait. The setting is process-wide. Clearing it could disable geometry for another assistive app.

At a new position, Chrome [answers from the frames it has](https://github.com/chromium/chromium/blob/159.0.8154.113/ui/accessibility/platform/browser_accessibility_manager.cc#L2094-L2145) and only then asks the page which element is there. The first answer can be the next part of a wrapped paragraph, so parry asks again before it gives up.

### Choosing a voice

1. Open **Reading** with Kokoro selected. Check that the US English list starts with Adam and marks Heart as the default. Search for Bella, play the sample and close the picker. Confirm that the preview stops and the saved voice stays the same.
2. Reopen the picker and switch to Italian in the language dropdown. Preview Nicola and Sara, select one by name and check that **Listen** reads the Italian sample. Switch providers and back to verify that the choice persists.
3. In **Mac voices**, check the available quality headings and the separate novelty section. If a name appears in several tiers, search for the name and a tier together. Confirm that only the matching version remains and that selecting it shows the correct tier in Settings. With a Premium voice selected, use VoiceOver on **Download more voices** and check that it announces whether the instructions are expanded.
4. Press Down in an empty Search and check that the list starts at the current voice. Search for several matches. Press Tab or Down to enter the list, then use Up and Down to move between voices. Check that VoiceOver announces the current row. Press Space to preview and Escape to close without changing the saved voice. Repeat and press Return to save the highlighted voice. Press ⌘F from the list and check that typing filters voices. Close the picker and check that ⌘F focuses the sidebar again. Check that typing a space in Search still works and that Return selects a unique match such as `Ava · Premium` when installed.

### Opening Settings

1. With Settings closed and TextEdit in front, click **Settings…** in the parrot menu. Type `voice` immediately. Check that Search filters the sidebar and TextEdit receives no text. Press ⌘W and check that typing returns to TextEdit.
2. Reopen **Settings…** using the arrow keys and Return. Check that Reading opens with Search focused. Press Return with Search empty and confirm Reading stays selected. Check that ⌘W returns focus to TextEdit.
3. Open Reading, select text in the sample, switch to another Space and choose **Settings…** again. The same window should come forward on that Space with Reading selected. Check that ⌘C still copies the sample selection and ⌘F focuses Search.
4. With a search that hides the destination, choose the menu’s Accessibility warning. Check that Settings comes forward with Search cleared and **Permissions** selected. Repeat with the **Shortcut unavailable** warning (start parry while another app holds its shortcut exclusively) and check for **General**. Release the shortcut and refocus Settings. Check that the warning clears and the menu shows the shortcut again. Repeat with a shared shortcut and check that both apps can use it.
5. Close Settings and open the running app again from Finder. Check that Settings reopens on the last page. With permissions granted and the shortcut available, check that launching at login leaves the foreground app alone.

### Per-app access on macOS 27.3 or later

If parry already has access to all apps, check that **Accessibility** shows **Allowed** without instructions to add apps.

1. Use **Choose Apps** to allow only TextEdit. Confirm that parry reads selected text in TextEdit. In **Permissions**, check that **Accessibility** explains how to add more apps with ⓘ and +, keeps **Open System Settings** available and shows no **Allowed** badge.
2. With Safari in front, try the shortcut and the play button in the parrot menu separately. Both should bring **Permissions** to the front, name Safari and show **Open System Settings** without an **Allowed** badge for Accessibility.
3. Try **Read on hover** in Safari. Confirm that Safari keeps focus and the warning in the parrot menu opens **Permissions**.
4. With TextEdit in front and no text selected, point to text in a visible Safari window and press the shortcut. Check that the warning names Safari. Select text in TextEdit and repeat. The selection should take priority.
5. Click **Open System Settings** under **Accessibility**. In **System & App Protection Override**, click ⓘ next to parry, add Safari with **+**, choose **Ask First** and click **Done**. Try reading in Safari again. If parry shows the warning, click **Open System Settings** to request access. Accept the temporary permission prompt when it appears.
6. Return to parry and check that the warning clears. Read selected text on a webpage, then try a blank area with the selection cleared. Neither should reopen **Permissions**. Over the blank area, **No text found** should appear beside the pointer for two seconds without taking focus. Rest the pointer there with hover on and check that no message appears.

### Checking for updates

1. In General, click **Check for Updates…**. Compare the result with the [latest public release](https://github.com/marcoienibot/parry/releases/latest). While checking, the button should be disabled.
2. Try again offline. Confirm the failure message appears and **Open Releases Page** points to the same public GitHub page. Reconnect and retry.
3. Switch to Reading during a check. Return to General and confirm the check was cancelled and no stale result appears.
4. Open a disposable copy of an older build with the in-app installer in a writable folder. Check for updates and choose **Install and Relaunch**. Switch pages and return during the download. Check that the progress indicator remains visible and the button is disabled. After relaunch, confirm the new version is at the same path and the shortcut still works.
5. Try installing offline after a successful check. Confirm the original app stays open, the failure message and release link appear and you can check again. For a copy running from a read-only disk image, confirm the release link is available without an install button.
6. Quit parry while the update image is mounted. Confirm the image is ejected, the temporary files are removed and the original app still opens.
7. Start the update again and leave the **Restore Defaults** confirmation open. After relaunch, check that only the updated copy is running.

## Package

```sh
scripts/build-app.sh
scripts/prepare-speech.sh .build/parry.app/Contents --sources
codesign --force --options runtime --sign - .build/parry.app
scripts/package-dmg.sh
```

The second step refreshes the helper and assembles the separate source archive. Sign the app again after refreshing the helper. The packaging script verifies the disk image, mounts it read-only and checks the enclosed app and nested signatures, bundle metadata, executables, localizations, speech files, notices and Applications shortcut. Only a verified image and its SHA-256 file go into `dist/`. If packaging fails, an older image can still be there.

Packaging runs locally. It checks for required files without running the speech engine. Run the bundled voice checks above and launch a copy from the image before distributing. Attach `.work/speech/parry-speech-sources.zip` beside the DMG. See [speech sources and notices](speech.md).
