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
@Test(.enabled(if: ProcessInfo.processInfo.environment["PARRY_TEST_CONTENTS"] != nil),
      arguments: KokoroQuality.allCases)
func speechRendersOfflineWithLanguageAndSpeedChanges(quality: KokoroQuality) throws {
    let contents = try #require(ProcessInfo.processInfo.environment["PARRY_TEST_CONTENTS"])
    let filter = try SpeechFilter(contents: URL(fileURLWithPath: contents).standardizedFileURL, quality: quality)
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
func speechChangingQualityReplacesTheWarmHelper() async throws {
    let path = try #require(ProcessInfo.processInfo.environment["PARRY_TEST_CONTENTS"])
    let contents = URL(fileURLWithPath: path).standardizedFileURL
    let files = FileManager.default
    let fixture = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let models = fixture.appendingPathComponent("Resources/Kokoro")
    try files.createDirectory(at: models, withIntermediateDirectories: true)
    defer { try? files.removeItem(at: fixture) }

    // Expose only compact weights. A stale helper would incorrectly succeed for full.
    for folder in ["Helpers", "Frameworks"] {
        try files.createSymbolicLink(at: fixture.appendingPathComponent(folder),
                                     withDestinationURL: contents.appendingPathComponent(folder))
    }
    let source = contents.appendingPathComponent("Resources/Kokoro")
    for file in try files.contentsOfDirectory(at: source, includingPropertiesForKeys: nil)
        where file.lastPathComponent != "model.onnx" {
        try files.createSymbolicLink(at: models.appendingPathComponent(file.lastPathComponent), withDestinationURL: file)
    }
    let worker = SpeechWorker(contents: fixture)
    func render(_ quality: KokoroQuality) async -> Data? {
        await withCheckedContinuation { result in
            _ = worker.render("Hello.", voice: SpeechVoice.kokoro[0], speed: 1, quality: quality) {
                result.resume(returning: $0)
            }
        }
    }
    #expect(await render(.compact) != nil)
    #expect(await render(.full) == nil)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["PARRY_TEST_CONTENTS"] != nil),
      arguments: KokoroQuality.allCases)
func speechCancelsExpensiveWorkWithoutWaitingForTheWholePhrase(quality: KokoroQuality) async throws {
    let path = try #require(ProcessInfo.processInfo.environment["PARRY_TEST_CONTENTS"])
    let filter = try SpeechFilter(contents: URL(fileURLWithPath: path).standardizedFileURL, quality: quality)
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

@Test func speechSplitsAtNaturalBreaksAndPacesPrefetch() {
    let source = "Dr. Green arrived. She sat down, opened a book and started to read aloud to her friends."
    let phrases = SpeechPhrases(source).map(\.text)
    #expect(phrases.first == "Dr. Green arrived.")
    #expect(phrases.dropFirst().first == "She sat down,")
    #expect(phrases.dropFirst(2).first?.count ?? 0 <= 32)
    #expect(phrases.joined(separator: " ") == source)
    let titleAtLimit = "The final speaker this week is Dr. Green from London."
    #expect(SpeechPhrases(titleAtLimit).contains { $0.text.contains("Dr. Green") })
    #expect(SpeechPhrases("Hi. It is good to see you!").map(\.text) == ["Hi. It is good to see you!"])
}

@Test func speechKeepsWordsIntactOutsideThePreferredBreakWindow() {
    #expect(SpeechPhrases("Great news. I got $1,250,000 today.").map(\.text) ==
            ["Great news.", "I got", "$1,250,000 today."])
    #expect(SpeechPhrases("Go to https://github.com/marcoieni/parry for details.").map(\.text) ==
            ["Go to", "https://github.com/marcoieni/parry", "for details."])
    for source in ["He paid up. $1,250,000 was raised today.",
                   "See https://github.com/marcoieni/parry for details.",
                   String(repeating: "a", count: 48) + " after the long token."] {
        #expect(SpeechPhrases(source).map(\.text).joined(separator: " ") == source)
    }
    let unbroken = String(repeating: "x", count: 160)
    #expect(SpeechPhrases(unbroken).allSatisfy { $0.text.count <= 52 })
    #expect(SpeechPhrases("नमस्ते। यह तोता है।").map(\.text) == ["नमस्ते।", "यह तोता है।"])
}

@Test func speechRetainsOffsetsAcrossHardWrapsAndZeroWidthSpaces() throws {
    let source = "\u{200B}  Green\r\nparrots fly\nhigh.\n\n\u{200B}Next paragraph."
    let parts = Array(SpeechPhrases(source))
    let first = try #require(parts.first)
    #expect(first.spokenText == "Green parrots fly high.")
    #expect(first.range.location == 3)
    #expect(parts.count == 2)
    for part in parts {
        #expect((source as NSString).substring(with: part.range) == part.text)
    }
    #expect(parts.flatMap(\.onsets).map { (source as NSString).substring(with: $0.range) } ==
            ["Green", "parrots", "fly", "high", "Next", "paragraph"])
}

@Test func speechPrefetchDeliversSuccessOrFailureOnlyAfterPlaybackEnds() {
    let phrase = SpeechPhrase(text: "Ready", range: NSRange(location: 0, length: 5))
    var next = SpeechPrefetch<Int>.ready(1, phrase)
    guard case .waiting = next.take(playing: true),
          case .ready(1, _) = next.take(playing: false),
          case .waiting = next.take(playing: false) else {
        Issue.record("Prefetched audio must be delivered once, after the current phrase.")
        return
    }
    next = .finished(false)
    guard case .waiting = next.take(playing: true),
          case .finished(false) = next.take(playing: false),
          case .waiting = next.take(playing: false) else {
        Issue.record("A failed prefetch must not interrupt the current phrase.")
        return
    }
}
