import Foundation
import Testing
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
