import AppKit
import ParryCore
import Testing
@testable import parry

@Test func captureDetailFollowsHighlightScope() {
    #expect(Scope.word.captureDetail == .words)
    #expect(Scope.line.captureDetail == .lines)
    #expect(Scope.off.captureDetail == .none)
}

@Test func movingToAnotherDwellPointDoesNotRestartASelection() {
    var dwell = Dwell()
    let selected = Passage(text: "selected text", isSelection: true)
    let other = Passage(text: "a different selection", isSelection: true)
    #expect((dwell.remember(selected)) == true)
    #expect((dwell.moved(to: CGPoint(x: 200, y: 440))) == true)
    #expect((dwell.remember(selected)) == false)
    #expect((dwell.remember(other)) == true)
    #expect((dwell.remember(other)) == false)
    #expect((dwell.remember(Passage(text: "a different selection"))) == true)
    #expect((dwell.remember(other)) == true)
    dwell = Dwell()
    #expect((dwell.remember(other)) == true)
}

@Test func sampleFollowsUtteranceRangesInsideTheOriginalSelection() {
    let full = "🦜 Green parrot on a perch" as NSString
    let selected = full.range(of: "Green parrot")
    let spoken = (full.substring(with: selected) as NSString).range(of: "parrot")
    #expect(previewRangeInSample(spoken, selection: selected) == full.range(of: "parrot"))
    #expect(previewRangeInSample(spoken, selection: nil) == spoken)
    #expect(previewRangeInSample(spoken, selection: NSRange(location: 12, length: 0)) == spoken)
    #expect(previewRangeInSample(NSRange(location: 6, length: 8), selection: selected) == nil)
    #expect(previewRangeInSample(NSRange(location: NSNotFound, length: 0), selection: selected) == nil)
}

@Test func scrollingPreservesTheCurrentSelectionFingerprint() {
    var dwell = Dwell()
    let selected = Passage(text: "selected text", isSelection: true)
    #expect((dwell.remember(selected)) == true)
    dwell.resetPosition()
    #expect((dwell.remember(selected)) == false)
}

@Test func partialPreferencesKeepUnrelatedSettings() throws {
    let saved = Data(#"{"hover":true,"speed":1.3,"style":"oldStyle","voices":{"kokoro":"35"}}"#.utf8)
    let preferences = try JSONDecoder().decode(Preferences.self, from: saved)
    #expect(preferences.hover)
    #expect(preferences.speed == 1.3)
    #expect(preferences.voices["kokoro"] == "35")
    #expect(preferences.quality == .full)
    #expect(preferences.style == .fill)
    #expect(preferences.opacity == Preferences().opacity)
}

@Test @MainActor func settingsResetCancelsReadingAndSavesDefaults() throws {
    _ = NSApplication.shared
    let suite = UUID().uuidString
    let store = try #require(UserDefaults(suiteName: suite))
    defer { store.removePersistentDomain(forName: suite) }
    store.set(true, forKey: "introduced")
    var changed = Preferences()
    changed.hover = true
    changed.delay = 1.5
    changed.provider = .system
    changed.quality = .compact
    changed.voices = ["system": "test", "kokoro": "35"]
    changed.speed = 1.3
    changed.scope = .line
    changed.style = .outline
    changed.tint = Tint.palette[2]
    changed.opacity = 0.9
    changed.save(to: store)
    let reader = Reader(store: store)
    #expect(reader.preferences == changed)
    reader.lookup(for: .shortcut) { nil }
    reader.restoreDefaults()
    #expect(reader.active == nil)
    #expect(reader.preferences == Preferences())
    #expect(Preferences.load(from: store) == Preferences())
    #expect(store.bool(forKey: "introduced"))
}

@Test func kokoroQualityPersistsAcrossProvidersAndSurvivesUnknownValues() throws {
    var settings = Preferences()
    settings.quality = .compact
    settings.provider = .system
    let data = try JSONEncoder().encode(settings)
    var restored = try JSONDecoder().decode(Preferences.self, from: data)
    restored.provider = .kokoro
    #expect(restored.quality == .compact)

    let unknown = Data(#"{"quality":"future","speed":1.3}"#.utf8)
    let recovered = try JSONDecoder().decode(Preferences.self, from: unknown)
    #expect(recovered.quality == .full)
    #expect(recovered.speed == 1.3)
}

@Test func shortcutSelectionOutlivesTheMenuAndHoverChanges() {
    var dwell = Dwell()
    let selection = Passage(text: "read only this", isSelection: true)
    #expect((dwell.remember(selection, trigger: .shortcut)) == true)
    dwell.resetPosition()
    #expect((dwell.remember(selection, trigger: .hover)) == false)
    #expect((dwell.remember(selection, trigger: .shortcut)) == true)
    #expect((dwell.remember(selection, trigger: .hover)) == false)
}

@Test @MainActor func pointerChangesCancelPendingShortcutReads() async {
    _ = NSApplication.shared
    let reader = Reader()
    for event in [NSEvent.EventType.leftMouseDown, .scrollWheel] {
        reader.lookup(for: .shortcut) { nil }
        #expect(reader.active == .shortcut)
        reader.pointerInteraction(event)
        #expect(reader.active == nil)
        await Task.yield()
        #expect(reader.feedback == nil)
    }
}

@Test @MainActor func shortcutTakesPriorityOverHoverButCancelsItsOwnLookup() {
    _ = NSApplication.shared
    let reader = Reader()
    var requestedAccess = false
    reader.showPermissions = { requestedAccess = true }
    reader.lookup(for: .shortcut) { nil }
    reader.toggle(at: .zero, local: true)
    #expect(reader.active == nil)
    #expect(reader.feedback == nil)
    reader.lookup(for: .hover) { nil }
    reader.toggle(at: .zero, local: true)
    #expect(reader.active == nil)
    #expect(reader.feedback == L("empty"))
    #expect(!requestedAccess)
}
