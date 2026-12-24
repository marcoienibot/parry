import Foundation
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
    dwell.scrolled()
    #expect((dwell.remember(selected)) == false)
}

@Test func partialPreferencesKeepUnrelatedSettings() throws {
    let saved = Data(#"{"hover":true,"speed":1.3,"style":"oldStyle","voices":{"kokoro":"35"}}"#.utf8)
    let preferences = try JSONDecoder().decode(Preferences.self, from: saved)
    #expect(preferences.hover)
    #expect(preferences.speed == 1.3)
    #expect(preferences.voices["kokoro"] == "35")
    #expect(preferences.style == .fill)
    #expect(preferences.opacity == Preferences().opacity)
}
