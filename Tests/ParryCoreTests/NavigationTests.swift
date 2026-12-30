import SwiftUI
import Testing
@testable import ParryCore
@testable import parry

@Test @MainActor func settingsSearchMatchesAllWordsOnOnePageInAnyOrder() {
    let navigation = Navigation()
    navigation.query = "  \t\n "
    #expect(navigation.results == Page.allCases)
    navigation.query = L("voice") + "  " + L("speed")
    #expect(navigation.results == [.reading])
    navigation.query = "Siri " + L("voice")
    #expect(navigation.results == [.reading])
    navigation.query = L("opacity") + "\t" + L("highlight")
    #expect(navigation.results == [.reading])
    navigation.query = L("opacity") + " " + L("speed")
    #expect(navigation.results == [.reading])
    navigation.query = L("opacity") + " " + L("delay")
    #expect(navigation.results.isEmpty)
}

@Test func settingsSearchFindsEveryPageAndSettingByItsName() throws {
    let folders = try FileManager.default.contentsOfDirectory(at: resources, includingPropertiesForKeys: nil)
    for language in folders.filter({ $0.pathExtension == "lproj" }).map({ $0.deletingPathExtension().lastPathComponent }) {
        let table = try translationTable(language), localize = { table[$0] ?? $0 }
        let titles = Page.allCases.map { localize($0.rawValue) }
        let settings = Page.allCases.map { Set($0.terms.filter { !$0.hasSuffix("Help") }.map(localize)) }
        for name in settings.reduce(Set(titles), { $0.union($1) }) {
            let first = try #require(Page.results(for: " \(name.lowercased())… ", localize: localize).first), i = Page.allCases.firstIndex(of: first)!
            // Two pages can have a setting of the same name, or one that is called like the other page.
            #expect(titles.contains(name) ? titles[i] == name : settings[i].contains(name), "\(language) \(name) \(first)")
        }
    }
    #expect(Page.results(for: "", localize: { $0 }) == Page.allCases)
    // The start of the Thai word for permissions only differs from the one for color by its vowel sign.
    let thai = try translationTable("th")
    #expect(Page.results(for: "สิ", localize: { thai[$0] ?? $0 }).first == .permissions)
}

@Test func settingsSearchMatchesTranslatedLabelsAndTypedEllipses() {
    for label in ["Restaurer les réglages…", "Restaurer les réglages …"] {
        let labels = ["general": "Général", "resetAll": label]
        for ending in [".", "..", "...", "…", " …"] {
            #expect(Page.general.matches("reglages\(ending) GENERAL", localize: { labels[$0] ?? "" }))
        }
    }
}

@Test func settingsSearchMatchesLocalizedSiriVoiceNames() {
    for name in ["Siri-Stimmen", "Siriの声"] {
        let labels = ["siriHelp": "macOS … \(name)"]
        #expect(Page.reading.matches(name, localize: { labels[$0] ?? $0 }))
        #expect(!Page.reading.matches("macOS", localize: { labels[$0] ?? $0 }))
    }
}

@Test func settingsSearchMatchesLocalizedVoiceTiersAndDownloads() throws {
    let labels = try translationTable("de")
    for key in ["voiceLanguage", "basic", "enhanced", "premium", "novelty", "downloadVoices"] {
        let query = try #require(labels[key])
        #expect(Page.reading.matches(query, localize: { labels[$0] ?? "" }))
    }
}

@Test func settingsSearchKeepsVoiceGuidanceFromShadowingOtherPages() throws {
    let cases: [(String, String, Page)] = [
        ("en", "access", .permissions), ("en", "openSettings", .permissions)
    ]
    for (language, key, page) in cases {
        let labels = try translationTable(language)
        let query = try #require(labels[key])
        #expect(page.matches(query, localize: { labels[$0] ?? "" }))
        #expect(!Page.reading.matches(query, localize: { labels[$0] ?? "" }), "\(language) \(query)")
    }
}

@Test @MainActor func macVoiceLinkReachesReadAndSpeak() {
    #expect(VoicePicker.settingsURL.absoluteString ==
            "x-apple.systempreferences:com.apple.Accessibility-Settings.extension?TextToSpeech")
}

@Test func settingsSearchIncludesShortcutInstructions() {
    for key in ["record", "guide", "introduction", "press", "startReadingFrom", "word", "line"] {
        #expect(Page.general.matches(L(key)))
    }
}

@Test func settingsSearchIncludesResetHighlightOffAndSystemSettings() {
    #expect(Page.general.matches(L("resetAll")))
    #expect(Page.general.matches(L("reset")))
    #expect(Page.reading.matches(L("off")))
    #expect(Page.permissions.matches(L("openSettings")))
}

@Test func settingsLinksTargetSeparatePrivacyPanes() {
    #expect(ReadingPermission.access.settingsURL.absoluteString ==
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    #expect(ReadingPermission.screen.settingsURL.absoluteString ==
            "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
}

@Test @MainActor func settingsLinksRevealDestinationsHiddenBySearch() {
    let navigation = Navigation()
    let links: [(Page, String, Page)] = [
        (.permissions, "screen", .general),
        (.general, "hover", .permissions)
    ]
    for (source, term, destination) in links {
        navigation.page = source
        navigation.query = L(term)
        navigation.show(destination)
        #expect(navigation.page == destination)
        #expect(navigation.query.isEmpty)
        #expect(navigation.results.contains(destination))
    }
}

@Test @MainActor func settingsLinksKeepMatchingSearch() {
    let navigation = Navigation()
    let query = "  " + L("voice") + "  "
    navigation.query = query
    navigation.show(.reading)
    #expect(navigation.page == .reading)
    #expect(navigation.query == query)
    #expect(navigation.results.contains(.reading))
}

@Test @MainActor func findTargetsTheVoiceSearchOnlyWhileChoosing() {
    let navigation = Navigation()
    navigation.page = .reading
    #expect(navigation.findTarget == .findSettings)
    navigation.choosingVoice = true
    #expect(navigation.findTarget == .findVoice)
    navigation.choosingVoice = false
    #expect(navigation.findTarget == .findSettings)
}

@Test(arguments: [(.general, .permissions, .leftToRight), (.permissions, .general, .rightToLeft)] as [(Page, Page, LayoutDirection)])
@MainActor func theWholeRowOpensTheLinkedPage(page: Page, destination: Page, direction: LayoutDirection) async throws {
    if !NSApplication.shared.isRunning { NSApp.finishLaunching() }
    let navigation = Navigation(), reader = Reader(store: TestDefaults(), checkAccess: { _ in false })
    let window = NSWindow(contentRect: CGRect(x: 150, y: 100, width: 735, height: 700), styleMask: .borderless,
                          backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.alphaValue = 0
    let view = NSHostingView(rootView: Settings(reader: reader, navigation: navigation).environment(\.layoutDirection, direction))
    window.contentView = view
    window.orderFrontRegardless()
    defer { window.close() }
    let label = page == .general ? L("missing") : L("guide"), top = try #require(NSScreen.screens.first).frame.height

    /// The row's button, from the top left of the window
    func button() async throws -> CGRect {
        navigation.page = page
        var frame: CGRect?
        for _ in 0..<10 where frame == nil {
            try await Task.sleep(for: .milliseconds(100))
            let row = elements().first { $0.role == kAXButtonRole && ($0.value(kAXDescriptionAttribute) as? String)?.contains(label) == true }
            frame = row?.frame?.offsetBy(dx: -window.frame.minX, dy: window.frame.maxY - top)
        }
        return try #require(frame)
    }
    let row = try await button()
    let image = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds)), scale = CGFloat(image.pixelsWide) / view.bounds.width
    view.cacheDisplay(in: view.bounds, to: image)
    func brightness(_ point: CGPoint) throws -> CGFloat {
        try #require(image.colorAt(x: Int(point.x * scale), y: Int(point.y * scale))?.usingColorSpace(.deviceRGB)).brightnessComponent
    }
    func edges(_ distance: CGFloat) -> [CGPoint] {
        let area = row.insetBy(dx: distance, dy: distance)
        return [CGPoint(x: area.minX, y: area.midY), CGPoint(x: area.maxX, y: area.midY),
                CGPoint(x: area.midX, y: area.minY), CGPoint(x: area.midX, y: area.maxY)]
    }
    // The button ends where the row's background does.
    let (inside, outside) = try (Set(edges(2).map(brightness)), Set(edges(-2).map(brightness)))
    #expect(inside.count == 1 && outside.count == 1 && inside != outside, "\(inside) \(outside)")
    for point in edges(2) {
        _ = try await button()
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(try #require(NSEvent.mouseEvent(
                with: type, location: CGPoint(x: point.x, y: window.frame.height - point.y), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                clickCount: 1, pressure: 1)))
        }
        #expect(try await eventually { navigation.page == destination }, "\(point)")
    }
}
