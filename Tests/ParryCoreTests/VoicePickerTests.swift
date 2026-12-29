import AVFoundation
import SwiftUI
import Testing
@testable import ParryCore
@testable import parry

@Test func voiceGroupsKeepRegionalVariantsAndProviderOrder() throws {
    let voices = SpeechVoice.kokoro
    let locale = Locale(identifier: "it")
    let groups = VoiceGroup.grouped(voices, locale: locale)
    #expect(groups.count == 8)
    for group in groups {
        #expect(group.voices == voices.filter { $0.language == group.id })
        #expect(group.title == locale.localizedString(forIdentifier: group.id))
    }
    let us = try #require(groups.first { $0.id == "en-US" })
    let uk = try #require(groups.first { $0.id == "en-GB" })
    #expect(us.title != uk.title)
    #expect(us.voices.first?.name == "Heart")
    #expect(us.name(for: us.voices[0]) == "Heart")
    #expect(us.upgrade(for: us.voices[0]) == nil)
    let rows = us.sections(matching: "")
    #expect(rows.count == 1)
    #expect(rows.first?.id == nil)
    #expect(rows.first?.voices.prefix(4).map(\.name) == ["Adam", "Alloy", "Aoede", "Bella"])
    #expect(us.sections(matching: " HEart ").first?.voices == [us.voices[0]])
    let italian = try #require(groups.first { $0.id == "it" })
    for language in ["en", "fr", "ar"] {
        let translations = try translationTable(language)
        let label = try #require(translations["defaultVoice"])
        for query in [label, "Heart · " + label] {
            let results = us.sections(matching: query, defaultVoice: us.voices[0].id) { translations[$0] ?? $0 }
            #expect(VoiceGroup.submittedVoice(for: query, in: results) == voices.first)
        }
        #expect(italian.sections(matching: label, defaultVoice: us.voices[0].id) { translations[$0] ?? $0 }.isEmpty)
    }
    for (query, expected) in [("f", "Fenrir"), ("u", "Puck"), ("def", "Heart")] {
        let results = us.sections(matching: query, defaultVoice: us.voices[0].id) { _ in "Default" }
        #expect(VoiceGroup.submittedVoice(for: query, in: results)?.name == expected)
    }
    let ambiguous = us.sections(matching: "de", defaultVoice: us.voices[0].id) { _ in "Default" }
    #expect(VoiceGroup.submittedVoice(for: "de", in: ambiguous) == nil)
    #expect(italian.voices.map(\.name) == ["Sara", "Nicola"])
    #expect(italian.sections(matching: "").first?.voices.map(\.name) == ["Nicola", "Sara"])
}

@Test func voiceGroupsSortByDisplayLanguageAndDistinguishDuplicateNames() throws {
    let voices = ["es", "it", "fr", "it"].enumerated().map { index, language in
        SpeechVoice(id: String(index), name: "Alex", language: language, phonemizer: "")
    }
    let locale = Locale(identifier: "en")
    let groups = VoiceGroup.grouped(voices, locale: locale)
    #expect(groups.map(\.id) == ["fr", "it", "es"])
    let french = try #require(groups.first { $0.id == "fr" })
    #expect(french.name(for: voices[2]) == "Alex")
    let italian = try #require(groups.first { $0.id == "it" })
    #expect(italian.name(for: voices[1]) != italian.name(for: voices[3]))
    let reordered = try #require(VoiceGroup.grouped(voices.reversed(), locale: locale).first { $0.id == "it" })
    #expect(reordered.name(for: voices[1]) == italian.name(for: voices[1]))
}

private func macVoice(_ id: String, _ quality: AVSpeechSynthesisVoiceQuality, name: String = "Alex",
                      language: String = "en-US", novelty: Bool = false) -> SpeechVoice {
    SpeechVoice(id: id, name: name, language: language, phonemizer: "", quality: quality, isNovelty: novelty)
}

@Test func macVoiceSectionsLabelTiersOnceAndNumberOnlyIdenticalVariants() throws {
    let basic = macVoice("compact", .default)
    let duplicate = macVoice("super-compact", .default)
    let novelty = macVoice("novelty", .default, name: "Bells", novelty: true)
    let enhanced = macVoice("enhanced", .enhanced)
    let premium = macVoice("premium", .premium)
    let voices = [basic, novelty, enhanced, duplicate, premium]
    let locale = Locale(identifier: "en")
    let group = try #require(VoiceGroup.grouped(voices, locale: locale).first)
    let sections = group.sections(matching: "")
    #expect(sections.map(\.id) == ["premium", "enhanced", "basic", "novelty"])
    #expect(sections.map(\.voices) == [[premium], [enhanced], [basic, duplicate], [novelty]])
    #expect(group.rowName(for: premium) == "Alex")
    #expect(group.rowName(for: basic) == "Alex (\(1.formatted()))")
    #expect(group.name(for: premium) == "Alex · " + L("premium"))
    #expect(group.name(for: enhanced, includeRegion: true) == "Alex · " + group.title + " · " + L("enhanced"))
    #expect(group.name(for: basic).hasSuffix(L("basic")))
    #expect(group.name(for: basic) != group.name(for: duplicate))
    #expect(group.name(for: novelty) == "Bells · " + L("novelty"))
    #expect(group.name(for: novelty, includeRegion: true) == "Bells · " + group.title + " · " + L("novelty"))
    #expect(group.sections(matching: L("novelty")).map(\.voices) == [[novelty]])
    #expect(group.sections(matching: L("basic")).map(\.voices) == [[basic, duplicate]])
    let reordered = try #require(VoiceGroup.grouped(voices.reversed(), locale: locale).first)
    #expect(reordered.name(for: basic) == group.name(for: basic))
    #expect(reordered.sections(matching: "").map(\.voices) == sections.map(\.voices))
    #expect(group.sections(matching: "Alex (\(2.formatted()))").first?.voices == [duplicate])
}

@Test func voiceSearchSubmissionIgnoresBlankQueries() throws {
    let bella = try #require(SpeechVoice.kokoro.first { $0.name == "Bella" })
    let group = try #require(VoiceGroup.grouped([bella], locale: .current).first)
    for query in ["", "  \t\n ", " · "] {
        let sections = group.sections(matching: query)
        #expect(!sections.isEmpty)
        #expect(VoiceGroup.submittedVoice(for: query, in: sections) == nil)
    }
    let query = " bella "
    #expect(VoiceGroup.submittedVoice(for: query, in: group.sections(matching: query))?.name == "Bella")
}

@Test func voiceSearchMatchesTierWordPrefixesAndSubmitsOnlyUniqueResults() throws {
    let premium = macVoice("p", .premium, name: "Ava")
    let enhanced = macVoice("e", .enhanced, name: "Ava")
    let fred = macVoice("f", .default, name: "Fred")
    let reed = macVoice("r", .default, name: "Reed")
    let group = try #require(VoiceGroup.grouped([premium, enhanced, fred, reed], locale: .current).first)
    for query in ["Re", "Ed"] {
        let matches = group.sections(matching: query)
        #expect(matches.map(\.voices) == [[fred, reed]])
        #expect(VoiceGroup.submittedVoice(for: query, in: matches) == nil)
    }
    let tiers = group.sections(matching: "Ava")
    #expect(VoiceGroup.submittedVoice(for: "Ava", in: tiers) == nil)
    let thai = try translationTable("th")
    let matches = group.sections(matching: "ava ENH") { thai[$0] ?? $0 }
    #expect(VoiceGroup.submittedVoice(for: "ava ENH", in: matches) == enhanced)
    let french = try translationTable("fr")
    #expect(group.sections(matching: "qualite", localize: { french[$0] ?? $0 }).map(\.voices) == [[premium]])
}

@Test func voiceSearchIgnoresStandaloneSeparatorsInSuggestions() throws {
    let premium = macVoice("p", .premium, name: "Ava")
    let enhanced = macVoice("e", .enhanced, name: "Ava")
    let group = try #require(VoiceGroup.grouped([premium, enhanced], locale: .current).first)
    for query in [group.name(for: premium), "Ava · Premium", "Ava — Premium"] {
        let sections = group.sections(matching: query)
        #expect(sections.map(\.voices) == [[premium]])
        #expect(VoiceGroup.submittedVoice(for: query, in: sections) == premium)
    }
}

@Test func voiceSearchMatchesNamesAndTiersAndOmitsEmptySections() throws {
    let samantha = macVoice("s", .default, name: "Samantha")
    let monica = macVoice("m", .default, name: "Mónica")
    let downloaded = macVoice("e", .enhanced, name: "Mónica (Enhanced)")
    let group = try #require(VoiceGroup.grouped([samantha, downloaded, monica], locale: .current).first)
    #expect(group.sections(matching: "  MONICA ").map(\.voices) == [[downloaded], [monica]])
    #expect(group.sections(matching: "mon " + L("enhanced")).map(\.voices) == [[downloaded]])
    #expect(group.sections(matching: "missing").isEmpty)
    let basic = try #require(VoiceGroup.grouped([samantha, monica], locale: .current).first)
    #expect(basic.sections(matching: "").map(\.id) == ["basic"])
    #expect(basic.sections(matching: "").first?.voices == [monica, samantha])
}

@Test func macVoiceNamesRemoveOnlyTheReportedQualitySuffix() {
    let enhanced = macVoice("e", .enhanced, name: "Samantha (Enhanced)")
    let premium = macVoice("p", .premium, name: "Ava (Premium)")
    #expect(enhanced.baseName(localize: { _ in "Améliorée" }) == "Samantha")
    #expect(premium.baseName() == "Ava")
    #expect(macVoice("jp", .enhanced, name: "京子（拡張）").baseName(localize: { _ in "拡張" }) == "京子")
    let arabic = macVoice("ar", .enhanced, name: "ليلى \u{200F}(\u{200F}محسّن)\u{200F}")
    #expect(arabic.baseName(localize: { _ in "محسّن" }) == "ليلى")
    #expect(macVoice("f", .premium, name: "Ava（ｐＲＥＭＩＵＭ）").baseName() == "Ava")
    #expect(macVoice("m", .enhanced, name: "Alex (Premium)").baseName() == "Alex (Premium)")
    #expect(macVoice("b", .default, name: "Alex (Basic)").baseName() == "Alex (Basic)")
    #expect(macVoice("n", .premium, name: "Alex (US) (Premium)").baseName() == "Alex (US)")
    #expect(macVoice("x", .premium, name: "Alex (Premium) II").baseName() == "Alex (Premium) II")
}

@Test func macVoiceNamesMatchLocalizedSystemTiers() throws {
    let thai = try translationTable("th")
    for quality in [AVSpeechSynthesisVoiceQuality.enhanced, .premium] {
        let voice = macVoice("th", quality, name: "Kanya (คุณภาพสูง)")
        #expect(voice.baseName(localize: { thai[$0] ?? $0 }) == "Kanya")
    }
    let slovenian = try translationTable("sl")
    let voice = macVoice("sl", .enhanced, name: "Alex (Izboljšano)")
    #expect(voice.baseName(localize: { slovenian[$0] ?? $0 }) == "Alex")
}

@Test func macVoiceNamesWithAndWithoutTierSuffixMatchAndKeepStableNumbers() throws {
    let basic = macVoice("basic", .default, name: "Samantha")
    let enhanced = macVoice("1", .enhanced, name: "Samantha (Enhanced)")
    let duplicate = macVoice("2", .enhanced, name: "Samantha")
    let other = macVoice("3", .enhanced, name: "Ava")
    let voices = [basic, other, enhanced, duplicate]
    let group = try #require(VoiceGroup.grouped(voices, locale: .current).first)
    #expect(group.upgrade(for: basic) == enhanced)
    #expect(group.name(for: enhanced) == "Samantha (\(1.formatted())) · " + L("enhanced"))
    #expect(group.name(for: duplicate) == "Samantha (\(2.formatted())) · " + L("enhanced"))
    let reordered = try #require(VoiceGroup.grouped(voices.reversed(), locale: .current).first)
    #expect(reordered.name(for: enhanced) == group.name(for: enhanced))
}

@Test func macVoiceSuggestionPrefersPremiumThenMatchingNameWithinRegion() throws {
    let basic = macVoice("compact", .default)
    let enhanced = macVoice("enhanced", .enhanced)
    let premium = macVoice("premium", .premium, name: "Ava")
    let matching = macVoice("matching", .premium)
    let otherRegion = macVoice("uk", .premium, language: "en-GB")
    let novelty = macVoice("novelty", .premium, novelty: true)
    func group(_ options: [SpeechVoice]) throws -> VoiceGroup {
        let groups = VoiceGroup.grouped([basic, otherRegion, novelty] + options, locale: .current)
        return try #require(groups.first { $0.id == basic.language })
    }
    let none = try group([])
    #expect(none.upgrade(for: basic) == nil)
    let fallback = try group([enhanced])
    #expect(fallback.upgrade(for: basic) == enhanced)
    #expect(fallback.upgrade(for: enhanced) == nil)
    let available = try group([enhanced, premium])
    #expect(available.upgrade(for: basic) == premium)
    #expect(available.upgrade(for: enhanced) == premium)
    #expect(available.upgrade(for: premium) == nil)
    let multiple = try group([enhanced, premium, matching])
    #expect(multiple.upgrade(for: basic) == matching)
}

@Test @MainActor func macVoiceStartsWithTheBestOneForTheLanguageUnlessOneWasChosen() {
    let basic = macVoice("com.apple.voice.compact.en-GB.Daniel", .default, name: "Daniel", language: "en-GB")
    let enhanced = macVoice("com.apple.voice.enhanced.en-GB.Kate", .enhanced, name: "Kate", language: "en-GB")
    let premium = macVoice("com.apple.voice.premium.en-GB.Serena", .premium, name: "Serena", language: "en-GB")
    let eloquence = macVoice("com.apple.eloquence.en-GB.Reed", .default, name: "Reed", language: "en-GB")
    let others = [macVoice("com.apple.voice.premium.en-US.Ava", .premium, name: "Ava"),
                  macVoice("novelty", .premium, name: "Bells", language: "en-GB", novelty: true)]
    let store = TestDefaults()
    let reader = Reader(store: store, checkAccess: { _ in true })
    reader.preferences.provider = .system
    // The voice that macOS returns for the current language comes first.
    for (voices, expected) in [([basic] + others, basic), ([basic, enhanced] + others, enhanced),
                               ([basic, enhanced, premium] + others, premium), ([enhanced, basic, premium], enhanced),
                               ([eloquence, basic, premium], eloquence)] {
        reader.refreshVoices(voices)
        #expect(reader.voice == expected.id)
    }
    #expect(Preferences.load(from: store).voices.isEmpty)
    reader.voice = basic.id
    reader.refreshVoices([basic, enhanced, premium])
    #expect(reader.voice == basic.id)
}

@Test @MainActor func kazakhVoicesSpeakKazakhWithoutATranslationOfTheInterface() {
    let reader = Reader(store: TestDefaults(), checkAccess: { _ in true })
    reader.preferences.provider = .system
    reader.refreshVoices([macVoice("aru", .default, name: "Aru", language: "kk-KZ"), macVoice("ava", .premium, name: "Ava")])
    reader.voice = "aru"
    #expect(reader.sample.hasPrefix("Жасыл тотықұс"))
    reader.voice = "ava"
    #expect(reader.sample == L("sample"))
}

@Test @MainActor func macVoiceSurvivesCompactIdentifierChangesAndRelaunch() throws {
    let helper = try FakeHelper("cat > /dev/null")
    defer { helper.remove() }
    let store = TestDefaults()
    let fallback = macVoice("other", .default)
    let original = macVoice("com.apple.voice.super-compact.nl-NL.Xander", .default, name: "Xander", language: "nl-NL")
    let replacement = macVoice("com.apple.voice.compact.nl-NL.Xander", .default, name: "Xander", language: "nl-NL")
    let reader = Reader(store: store, checkAccess: { _ in true })
    reader.preferences.provider = .system
    reader.voice = original.id
    reader.refreshVoices([fallback, replacement, original])
    #expect(reader.voice == original.id)
    reader.refreshVoices([fallback, replacement])
    #expect(reader.voice == replacement.id)

    let reopened = Reader(store: store, checkAccess: { _ in true }, speech: SpeechEngine(files: helper.files))
    reopened.refreshVoices([fallback, replacement])
    #expect(reopened.voice == replacement.id)
    reopened.voice = replacement.id
    reopened.refreshVoices([fallback, original])
    #expect(reopened.voice == original.id)
    reopened.refreshVoices([fallback, macVoice("com.apple.voice.super-compact.nl-BE.Xander", .default),
                            macVoice("com.apple.voice.super-compact.nl-NL.Ellen", .default),
                            macVoice("com.apple.voice.premium.nl-NL.Xander", .premium)])
    #expect(reopened.voice == fallback.id)
    #expect(Preferences.load(from: store).voices["system"] == replacement.id)

    // A silent provider is enough to check that Stop stays on the voice being previewed.
    reopened.preferences.provider = .kokoro
    reopened.refreshVoices([fallback, original])
    reopened.preview(original)
    reopened.refreshVoices([fallback, replacement])
    #expect(reopened.previewVoice == replacement.id)
    reopened.stop()
}

@Test @MainActor func aSampleThatFailsSaysSoInTheVoiceList() async throws {
    if !NSApplication.shared.isRunning { NSApp.finishLaunching() }
    let helper = try FakeHelper("exit 1")
    let reader = Reader(store: TestDefaults(.kokoro), checkAccess: { _ in true }, speech: SpeechEngine(files: helper.files))
    defer { helper.remove() }
    reader.refreshVoices()
    let voice = try #require(reader.voices.first)
    let groups = VoiceGroup.grouped(reader.voices, locale: Locale(identifier: "en"))
    let view = NSHostingView(rootView: VoicePopover(reader: reader, groups: groups, current: try #require(groups.first { $0.id == voice.language })))
    let window = NSWindow(contentRect: CGRect(x: 150, y: 200, width: 400, height: 380), styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.alphaValue = 0
    window.contentView = view
    window.orderFrontRegardless()
    defer { window.close() }
    func views(in view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
    /// The message below the list makes it shorter.
    var height: CGFloat? { views(in: view).lazy.compactMap { ($0 as? NSTableView)?.enclosingScrollView?.frame.height }.first }
    try #require(try await eventually { height != nil })
    let full = try #require(height)
    func fail() async throws {
        reader.preview(voice)
        #expect(reader.previewVoice == voice.id && reader.feedback == nil)
        #expect(try await eventually { reader.feedback == L("failed") && (height ?? full) < full })
    }
    try await fail()
    try await fail()
    let field = try #require(views(in: view).lazy.compactMap { $0 as? NSTextField }.first { $0.isEditable })
    window.makeFirstResponder(field)
    (field.currentEditor() as? NSTextView)?.insertText("a", replacementRange: NSRange(location: 0, length: 0))
    #expect(try await eventually { reader.feedback == nil && height == full })
}

/// SwiftUI has no elements for VoiceOver until something asks the app for them.
func elements(in element: AXUIElement = AXUIElementCreateApplication(getpid())) -> [AXUIElement] {
    [element] + (element.value(kAXChildrenAttribute) as? [AXUIElement] ?? []).flatMap { elements(in: $0) }
}

/// The same elements inside the test. Performing an action through AXUIElement would stop the test's run loop.
func nodes(in parent: NSObject) -> [NSObject] {
    [parent] + (parent.value(forKey: "accessibilityChildren") as? [NSObject] ?? []).flatMap(nodes)
}

@Test @MainActor func smallButtonsHaveTheirOwnNameAndRoomToClick() async throws {
    if !NSApplication.shared.isRunning { NSApp.finishLaunching() }
    let navigation = Navigation(), reader = Reader(store: TestDefaults(), checkAccess: { _ in false })
    let window = NSWindow(contentRect: CGRect(x: 150, y: 100, width: 735, height: 700), styleMask: .borderless,
                          backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.alphaValue = 0
    window.contentView = NSHostingView(rootView: Settings(reader: reader, navigation: navigation))
    window.orderFrontRegardless()
    defer { window.close() }
    let top = try #require(NSScreen.screens.first).frame.height
    func buttons(on page: Page, _ names: [String]) async throws -> [CGRect] {
        navigation.page = page
        var frames = [String: CGRect](), found = [String]()
        for _ in 0..<10 where !names.allSatisfy(found.contains) {
            try await Task.sleep(for: .milliseconds(100))
            let buttons = elements().filter { $0.role == kAXButtonRole }
            found = buttons.compactMap { $0.value(kAXDescriptionAttribute) as? String }
            for button in buttons { if let name = button.value(kAXDescriptionAttribute) as? String { frames[name] = button.frame } }
        }
        #expect(Set(found).count == found.count, "\(found)")
        return try names.map { try #require(frames[$0], "\($0) \(found)") }
    }
    func click(_ x: CGFloat, _ y: CGFloat) throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(try #require(NSEvent.mouseEvent(
                with: type, location: window.convertPoint(fromScreen: CGPoint(x: x, y: top - y)), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                clickCount: 1, pressure: 1)))
        }
    }

    navigation.query = L("permissions")
    let clear = try await buttons(on: .permissions, ["clearSearch"].map(L) + ["access", "screen"].map { L("openSettings") + ", " + L($0) })[0]
    let field = try #require(elements().first { $0.role == kAXTextFieldRole }?.frame)
    // Sending a click to the text field would stop the test's run loop.
    #expect(window.contentView?.hitTest(window.convertPoint(fromScreen: CGPoint(x: field.maxX - 1, y: top - clear.midY))) is NSTextField)
    try click(field.maxX + 1, clear.midY - 11)
    #expect(try await eventually { navigation.query.isEmpty })

    // macOS can add a word such as “dark”.
    #expect(zip(Tint.names, ["yellow", "green", "blue", "purple", "red"]).allSatisfy { $0.contains($1) }, "\(Tint.names)")
    let swatches = try await buttons(on: .reading, Tint.names)
    for (swatch, tint) in zip(swatches, Tint.palette).reversed() {
        try click(swatch.midX + 11, swatch.midY + 11)
        #expect(try await eventually { reader.preferences.tint == tint })
    }
}

@Test @MainActor func voiceSearchFindsOtherLanguagesAndRegionsWhenTheChosenOneHasNoMatch() async throws {
    if !NSApplication.shared.isRunning { NSApp.finishLaunching() }
    let reader = Reader(store: TestDefaults(), checkAccess: { _ in true })
    reader.preferences.provider = .system
    reader.refreshVoices([macVoice("ava", .premium, name: "Ava"), macVoice("daniel", .default, name: "Daniel", language: "en-GB"),
                          macVoice("fiona", .enhanced, name: "Fiona", language: "en-GB"), macVoice("alice", .default, name: "Alice", language: "it-IT")])
    reader.voice = "ava"
    let groups = VoiceGroup.grouped(reader.voices, locale: Locale(identifier: "en"))
    let window = NSWindow(contentRect: CGRect(x: 150, y: 200, width: 400, height: 380), styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.alphaValue = 0
    window.contentView = NSHostingView(rootView: VoicePopover(reader: reader, groups: groups, current: try #require(groups.first { $0.id == "en-US" })))
    window.orderFrontRegardless()
    defer { window.close() }
    func field(in view: NSView) -> NSTextField? {
        (view as? NSTextField).flatMap { $0.isEditable ? $0 : nil } ?? view.subviews.lazy.compactMap(field).first
    }
    try #require(try await eventually { window.contentView.flatMap(field) != nil })
    let search = try #require(window.contentView.flatMap(field))
    window.makeFirstResponder(search)
    let editor = try #require(search.currentEditor() as? NSTextView)
    func names() -> [String] {
        elements().filter { $0.role == kAXButtonRole }.compactMap { $0.value(kAXDescriptionAttribute) as? String }
            .filter { $0.contains(" · ") && !$0.hasPrefix(L("preview")) }.map { $0.replacingOccurrences(of: LocalizedApplication.mark, with: "") }
    }
    let ava = "Ava · " + L("premium"), daniel = "Daniel · English (United Kingdom) · " + L("basic")
    let fiona = "Fiona · English (United Kingdom) · " + L("enhanced"), alice = "Alice · Italian (Italy) · " + L("basic")
    for (query, expected) in [("a", [ava]), ("i", [fiona, daniel, alice]), ("daniel", [daniel])] {
        editor.insertText(query, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        #expect(try await eventually { names() == expected }, "\(query) \(names())")
    }
    editor.insertNewline(nil)
    #expect(try await eventually { reader.voice == "daniel" })
}

@Test @MainActor func theWholeRowExpandsTheDownloadInstructions() async throws {
    if !NSApplication.shared.isRunning { NSApp.finishLaunching() }
    let reader = Reader(store: TestDefaults(), checkAccess: { _ in true })
    reader.preferences.provider = .system
    reader.refreshVoices([macVoice("premium", .premium)])
    let window = NSWindow(contentRect: CGRect(x: 150, y: 200, width: 500, height: 300), styleMask: .borderless,
                          backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.alphaValue = 0
    window.contentView = NSHostingView(rootView: Form {
        VoicePicker(reader: reader, choosing: .constant(false))
    }.formStyle(.grouped))
    window.orderFrontRegardless()
    defer { window.close() }

    func row() -> AXUIElement? {
        let rows = elements().filter { $0.value(kAXDescriptionAttribute) as? String == L("downloadVoices") }
        return rows.count == 1 && rows[0].role == kAXDisclosureTriangleRole ? rows[0] : nil
    }
    // What VoiceOver announces. Asking all the time would keep SwiftUI from updating it.
    func isExpanded(_ expected: Bool) async throws -> Bool {
        for _ in 0..<5 {
            try await Task.sleep(for: .milliseconds(200))
            if row()?.value(kAXValueAttribute) as? Bool == expected { return true }
        }
        return false
    }
    try #require(try await isExpanded(false))
    let top = try #require(NSScreen.screens.first).frame.height
    // The arrow, the text, the end of the row, and above and below the text
    for (x, y) in [(27, 0), (60, 0), (440, 0), (200, -18), (200, 18)] as [(CGFloat, CGFloat)] {
        for expected in [true, false] {
            let frame = try #require(row()?.frame)
            let point = window.convertPoint(fromScreen: NSPoint(x: frame.minX + x, y: top - frame.midY - y))
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                window.sendEvent(try #require(NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
                try await Task.sleep(for: .milliseconds(20))
            }
            #expect(try await isExpanded(expected), "\(x) \(y)")
        }
    }
    let node = try #require(window.contentView.flatMap { nodes(in: $0).first { $0.value(forKey: "accessibilityLabel") as? String == L("downloadVoices") } })
    node.perform(NSSelectorFromString("accessibilityPerformPress"))
    #expect(try await isExpanded(true))
}

/// Without a voice for the current language, macOS says that it's Arabic.
@Test(arguments: [(["et-EE"], "ar-001", "en-US"), (["et-EE", "it-IT"], "it-IT", "it-IT"), (["nn-NO", "en-US"], "en-US", "nb-NO"),
                  (["fr-BE"], "fr-FR", "fr-FR"), (["ar-EG"], "ar-001", "ar-001")])
func macVoicesStartWithAPreferredLanguage(languages: [String], current: String, expected: String) {
    #expect(SpeechVoice.installed(for: languages, current: current).first?.language == expected)
}

@Test @MainActor func aMacVoiceSpeaksTheLanguageOfEachKokoroVoice() {
    let engine = SpeechEngine(), languages = Set(engine.voices(for: .kokoro).map(\.language))
    #expect(Set(languages.map { engine.voices(for: .system, startingWith: $0).first?.language }) ==
            ["en-US", "en-GB", "es-ES", "fr-FR", "hi-IN", "it-IT", "pt-BR", "zh-CN"])
}
