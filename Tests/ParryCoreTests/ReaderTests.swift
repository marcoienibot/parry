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
