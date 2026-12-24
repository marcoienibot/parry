import Foundation
import Testing
@testable import ParryCore

@Test func speechPhrasesRetainUTF16Offsets() {
    let source = " 💡 Café 👋🏾 can be a little complicated, even in English!\n Oggi è giovedì. 今天的天气很好。"
    let phrases = Array(SpeechPhrases(source))
    #expect(phrases.count >= 4)
    for phrase in phrases {
        #expect((source as NSString).substring(with: phrase.range) == phrase.text)
        let marks = phrase.onsets
        #expect(marks.first?.fraction == 0)
        #expect(marks.last?.fraction ?? 1 < 1)
        for mark in marks {
            #expect(NSIntersectionRange(mark.range, phrase.range) == mark.range)
        }
        for (previous, current) in zip(marks, marks.dropFirst()) {
            #expect(previous.fraction < current.fraction)
            #expect(NSMaxRange(previous.range) <= current.range.location)
        }
    }
    #expect(phrases.flatMap(\.onsets).map { (source as NSString).substring(with: $0.range) }.contains("Café"))
}

@Test func speechPhrasesSplitLongTokensAndIgnoreEmptySelections() {
    let short = "A green parrot flies over the sea."
    #expect(SpeechPhrases(short).map(\.text) == [short])
    let long = String(repeating: "abc123", count: 100)
    let pieces = Array(SpeechPhrases(long))
    #expect(pieces.map(\.text).joined() == long)
    #expect(pieces.allSatisfy { $0.text.count <= 52 })
    #expect(Array(SpeechPhrases(" \n\t.?! ")).isEmpty)
    #expect(SpeechPhrases("A.\r\nNext").map(\.text) == ["A.", "Next"])
}

@Test @MainActor func speechEngineRejectsEmptyInputAndOffersDistinctVoices() {
    let engine = SpeechEngine()
    let voices = engine.voices(for: .kokoro)
    #expect(voices.first?.id == "3")
    #expect(Set(voices.map(\.id)).count == voices.count)
    #expect(Set(voices.map(\.language)).count == 8)
    var completed: Bool?
    engine.speak("   ", provider: .kokoro, voice: "", speed: 1, onRange: { _ in
        Issue.record("An empty input cannot have a word range.")
    }, completion: { completed = $0 })
    #expect(completed == false)
    engine.stop()
    engine.stop()
}

@Test func speechHelperRejectsMissingBundle() {
    #expect(throws: (any Error).self) {
        _ = try SpeechFilter(contents: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
    }
}

/// Opt in by pointing PARRY_TEST_CONTENTS to an app built with prepare-speech.sh.
/// This exercises the real signed binaries without playing audio on the test Mac.
@Test(.enabled(if: ProcessInfo.processInfo.environment["PARRY_TEST_CONTENTS"] != nil))
func speechRendersOfflineWithLanguageAndSpeedChanges() throws {
    let contents = try #require(ProcessInfo.processInfo.environment["PARRY_TEST_CONTENTS"])
    let filter = try SpeechFilter(contents: URL(fileURLWithPath: contents).standardizedFileURL)
    func render(_ id: String, _ text: String, speed: Double = 1) throws -> Int {
        let voice = try #require(SpeechVoice.kokoro.first { $0.id == id })
        let data = try filter.render(text, voice: voice, speed: speed)
        #expect(data.prefix(4) == Data("RIFF".utf8))
        #expect(data[8..<12] == Data("WAVE".utf8))
        #expect(data.count > 5000)
        #expect(data.dropFirst(44).contains { $0 != 0 })
        return data.count
    }
    let slower = try render("3", "Take your time.", speed: 0.6)
    let faster = try render("3", "Take your time.", speed: 1.6)
    #expect(slower > faster)
    for (id, text) in [("20", "Good morning."), ("28", "Buenos días."), ("30", "Bonjour."),
                       ("31", "सुप्रभात।"), ("35", "Buongiorno."), ("42", "Bom dia."), ("45", "你好世界。")] {
        _ = try render(id, text)
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["PARRY_TEST_CONTENTS"] != nil))
func speechCancelsExpensiveWorkWithoutWaitingForTheWholePhrase() async throws {
    let path = try #require(ProcessInfo.processInfo.environment["PARRY_TEST_CONTENTS"])
    let filter = try SpeechFilter(contents: URL(fileURLWithPath: path).standardizedFileURL)
    let job = SpeechJob()
    let started = ContinuousClock.now
    let render = Task.detached {
        job.render(filter, text: String(repeating: "A lengthy phrase. ", count: 6),
                   voice: SpeechVoice.kokoro[0], speed: 0.6)
    }
    try await Task.sleep(for: .milliseconds(150))
    job.cancel()
    let result = await render.value
    #expect(result == nil)
    #expect(ContinuousClock.now - started < .seconds(5))
}
