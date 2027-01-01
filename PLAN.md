# parry 0.1.0

A menu bar reader for Apple silicon and macOS 27. Text, screen regions and speech stay on the Mac. No service, account, Python installation or network connection should be needed to read.

1. **Find text.** Ask Accessibility first for a selection in the front app, then for a line under the pointer. Fall back to on-device Vision OCR of a small region only when screen capture is permitted. Preserve UTF-16 ranges and screen positions. Never copy to the clipboard. Respect protected fields.
2. **Speak locally.** Start with installed macOS voices. Offer full-precision and 8-bit Kokoro weights as optional downloads and bundle their speech runtime, all pinned by checksum. Keep a voice per provider, adjust speed, support preview and immediate cancellation. Limit inference concurrency, split long passages and release the model after inactivity.
3. **Control reading.** Use a configurable global shortcut that toggles speech and an optional dwell trigger with motion cancellation and repeat suppression. Paint a click-through word or line highlight. Offer adjustable color, opacity and drawing style.
4. **Design and localize.** Draw a parrot for the menu bar and app. Use a searchable settings sidebar, grouped controls and inline explanations inspired by Bradipo. Guide first launch through permissions. Translate the interface into at least 50 languages and check key coverage and right-to-left layouts.
5. **Verify.** Run component tests, real offline inference, selection and OCR fixtures, shortcut and hover checks, visual walkthroughs with computer use, performance samples, and independent code reviews. Record tested behavior and gaps, including any permissions unavailable on the test Mac.
6. **Ship.** Review the pull requests, merge, build from main, verify the signature, mount the DMG and smoke-test its app. Document installation, limitations and third-party sources. Publish the verified image and checksum in GitHub Releases.
