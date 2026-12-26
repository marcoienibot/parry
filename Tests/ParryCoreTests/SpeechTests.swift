import Foundation
import Testing
@testable import ParryCore

@Test func speechPhrasesRetainUTF16Offsets() {
    let source = " 💡 Café 👋🏾 can be a little complicated, even in English!\n Oggi è giovedì. 今天的天气很好。"
    let phrases = Array(SpeechPhrases(source))
    #expect(phrases.count == 3)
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
    // Only Kokoro needs a letter or a number. Mac voices also say symbols and emoji.
    let silent = [(SpeechProvider.system, "   ")] + ["   ", ".", " \t…！？。", "👍", " \u{301}"].map { (.kokoro, $0) }
    for (provider, input) in silent {
        var results = [SpeechResult]()
        engine.speak(input, provider: provider, voice: "", speed: 1, onRange: { _ in
            Issue.record("An empty input cannot have a word range.")
        }, completion: { results.append($0) })
        #expect(results == [.empty])
    }
    engine.stop()
    engine.stop()
}

@Test func speechHelperRejectsMissingBundle() {
    #expect(throws: (any Error).self) {
        _ = try SpeechFilter(contents: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
    }
}

/// A stand-in for the native helper that needs no model. It logs each launch, then runs a
/// shell script in which `$launch` counts from 1 and `reply` answers a request with audio.
struct FakeHelper {
    let contents = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var log: URL { contents.appendingPathComponent("Resources/Kokoro/launches") }

    init(_ script: String) throws {
        let files = FileManager.default
        let helper = contents.appendingPathComponent("Helpers/parry-speech")
        for folder in [helper, log] {
            try files.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        try Data("""
        #!/bin/sh
        echo "$@" >> launches
        echo $$ > pid
        launch=$(($(wc -l < launches)))
        reply() { read request && printf '\\054\\0\\0\\0' && head -c 44 /dev/zero; }
        \(script)
        """.utf8).write(to: helper)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)
    }

    /// The arguments of each launch, oldest first.
    var launches: [String] {
        let text = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
        return text.split(separator: "\n", omittingEmptySubsequences: false).dropLast().map(String.init)
    }

    var isRunning: Bool {
        let text = try? String(contentsOf: log.deletingLastPathComponent().appendingPathComponent("pid"), encoding: .utf8)
        guard let pid = text.flatMap({ pid_t($0.trimmingCharacters(in: .newlines)) }) else { return false }
        return kill(pid, 0) == 0
    }

    func remove() { try? FileManager.default.removeItem(at: contents) }
}

/// Wait for work on another queue or in the helper, without a fixed delay.
func eventually(_ condition: () -> Bool) async throws -> Bool {
    for _ in 0..<500 {
        if condition() { return true }
        try await Task.sleep(for: .milliseconds(10))
    }
    return condition()
}

private func render(_ text: String, with worker: SpeechWorker) async -> Data? {
    await withCheckedContinuation { result in
        _ = worker.render(text, voice: SpeechVoice.kokoro[0], speed: 1, quality: .full) { result.resume(returning: $0) }
    }
}

@Test(arguments: [(1, true), (2, false)])
func speechRetriesAFailedPhraseOnce(failures: Int, succeeds: Bool) async throws {
    let helper = try FakeHelper("[ $launch -gt \(failures) ] || exit 1; reply; cat > /dev/null")
    defer { helper.remove() }
    #expect((await render("Hello.", with: SpeechWorker(contents: helper.contents)) != nil) == succeeds)
    #expect(helper.launches.count == 2)
}

@Test func speechReplacesAHelperThatDiedWhileIdle() async throws {
    let helper = try FakeHelper("reply")
    defer { helper.remove() }
    let worker = SpeechWorker(contents: helper.contents)
    #expect(await render("Hello.", with: worker) != nil)
    #expect(await render("Hello again.", with: worker) != nil)
    #expect(helper.launches.count == 2)
}

@Test func speechStartsAFreshHelperAfterACancelledPhrase() async throws {
    let helper = try FakeHelper("[ $launch -eq 1 ] || reply; cat > /dev/null")
    defer { helper.remove() }
    let worker = SpeechWorker(contents: helper.contents)
    let job = worker.render("Cancelled.", voice: SpeechVoice.kokoro[0], speed: 1, quality: .full) { _ in
        Issue.record("A cancelled phrase must not complete.")
    }
    try #require(try await eventually { helper.launches.count == 1 })
    job.cancel()
    #expect(await render("Next.", with: worker) != nil)
    #expect(helper.launches.count == 2)
}

@Test func speechReadsWithThePreparedHelper() async throws {
    let helper = try FakeHelper("reply; [ $launch -eq 1 ] || cat > /dev/null")
    defer { helper.remove() }
    let worker = SpeechWorker(contents: helper.contents)
    for launch in 1...2 {
        // The first helper exits after its reply. Preparing again has to replace it.
        worker.prepare(quality: .full)
        try #require(try await eventually { helper.launches.count == launch })
        #expect(await render("Hello.", with: worker) != nil)
        #expect(helper.launches.count == launch)
        try #require(try await eventually { launch == 2 || !helper.isRunning })
    }
}

@Test func speechReleasesAPreparedHelperWhenNothingIsRead() async throws {
    let helper = try FakeHelper("cat > /dev/null")
    defer { helper.remove() }
    let worker = SpeechWorker(contents: helper.contents, idle: 2)
    worker.prepare(quality: .full)
    #expect(try await eventually { helper.isRunning })
    #expect(try await eventually { !helper.isRunning })
    withExtendedLifetime(worker) {}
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

/// Link to the built app's speech files, leaving one out.
private func speechContents(without missing: String) throws -> URL {
    let path = try #require(ProcessInfo.processInfo.environment["PARRY_TEST_CONTENTS"])
    let contents = URL(fileURLWithPath: path).standardizedFileURL
    let files = FileManager.default
    let fixture = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let models = fixture.appendingPathComponent("Resources/Kokoro")
    try files.createDirectory(at: models, withIntermediateDirectories: true)
    for folder in ["Helpers", "Frameworks"] {
        try files.createSymbolicLink(at: fixture.appendingPathComponent(folder),
                                     withDestinationURL: contents.appendingPathComponent(folder))
    }
    let source = contents.appendingPathComponent("Resources/Kokoro")
    for file in try files.contentsOfDirectory(at: source, includingPropertiesForKeys: nil)
        where file.lastPathComponent != missing {
        try files.createSymbolicLink(at: models.appendingPathComponent(file.lastPathComponent), withDestinationURL: file)
    }
    return fixture
}

/// sherpa-onnx exits if its settings file is missing. The failure shows that each model reads its own.
@Test(.enabled(if: ProcessInfo.processInfo.environment["PARRY_TEST_CONTENTS"] != nil),
      arguments: [(KokoroQuality.full, "model.cfg"), (.compact, "model.int8.cfg")])
func speechHelperReadsTheRuntimeSettingsForItsModel(quality: KokoroQuality, settings: String) throws {
    let fixture = try speechContents(without: settings)
    defer { try? FileManager.default.removeItem(at: fixture) }
    let filter = try SpeechFilter(contents: fixture, quality: quality)
    #expect(throws: (any Error).self) { try filter.render("Hello.", voice: SpeechVoice.kokoro[0], speed: 1) }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["PARRY_TEST_CONTENTS"] != nil))
func speechChangingQualityReplacesTheWarmHelper() async throws {
    // Expose only compact weights. A stale helper would incorrectly succeed for full.
    let fixture = try speechContents(without: "model.onnx")
    defer { try? FileManager.default.removeItem(at: fixture) }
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

@Test func speechKeepsOrdinarySentencesIntactEvenAfterShortPlayback() {
    let sentence = "After the rain stopped we walked across the bridge and followed the river all the way home."
    #expect(SpeechPhrases(sentence).map(\.spokenText) == [sentence])
    let sentences = ["Dr. Green arrived.", sentence, "She sat down, opened a book and started to read aloud to her friends."]
    #expect(SpeechPhrases(sentences.joined(separator: " ")).map(\.spokenText) == sentences)
    #expect(SpeechPhrases("Hi. It is good to see you!").map(\.text) == ["Hi. It is good to see you!"])
}

@Test func speechPrefersShortAndQuotedSentencesToBreakingTheNextOne() {
    let next = "After the rain stopped we walked across the bridge and followed the river all the way home before dark that night."
    for opening in ["Hello.", "“Are you coming with us today?”",
                    "He asked, “Did she say ‘today?’”", "(It had been raining all day.)"] {
        #expect(SpeechPhrases(opening + " " + next).map(\.text) == [opening, next])
    }
}

@Test func speechKeepsQuotedDialogueAndAbbreviationsWithinSentences() {
    for sentence in ["Use “e.g.” for examples.", "Use \"i.e.\" to clarify.",
                     "“Are you coming with us today?” she asked quietly."] {
        #expect(SpeechPhrases(sentence).map(\.text) == [sentence])
    }
    let wrapped = "“Are you coming with us today?”\nshe asked quietly."
    #expect(SpeechPhrases(wrapped).map(\.spokenText) == ["“Are you coming with us today?” she asked quietly."])
    for opening in ["U.S. officials", "U.S. President", "J. K. Rowling", "St. Louis"] {
        var report = SpeechPhrases(opening + " " + String(repeating: "rain ", count: 24))
        #expect(report.next()?.text.hasPrefix(opening) == true)
    }
}

@Test func speechKeepsMandarinSentencesIntactWithoutSpaces() {
    let sentences = ["今天天气很好，我们打算一起去附近的公园散步。", "我们打算在今天下午一起去附近的公园散步。"]
    #expect(SpeechPhrases(sentences.joined()).map(\.text) == sentences)
}

@Test func speechFallsBackToEarlyPunctuationBeforeSplittingWords() {
    let first = "After the rain stopped,"
    let second = "we walked across the wooden bridge and followed the river all the way home before the next storm arrived."
    #expect(SpeechPhrases(first + " " + second).map(\.text) == [first, second])
    let chinese = ["天气真好，", "我们一起去附近的超市买一些新鲜水果然后沿着河边的小路慢慢走回家给大家准备午饭吧。"]
    #expect(SpeechPhrases(chinese.joined()).map(\.text) == chinese)
}

@Test func speechSplitsLongSentencesAtClausesThenPacesWordBreaks() throws {
    let first = "After the rain stopped, we crossed the river and walked into town,"
    let second = "the children climbed the narrow stairs to the top of the hill to see the sun rise."
    #expect(SpeechPhrases(first + " " + second).map(\.text) == [first, second])

    let words = Array(repeating: "wave", count: 60).joined(separator: " ")
    let phrases = SpeechPhrases("It was late. " + words).dropFirst().map(\.text)
    let early = try #require(phrases.first)
    let later = try #require(phrases.dropFirst().first)
    #expect(early.count < later.count)
    #expect(phrases.allSatisfy { $0.count <= 120 })
    #expect(phrases.joined(separator: " ") == words)
}

@Test func speechKeepsWordsIntactOutsideThePreferredBreakWindow() {
    #expect(SpeechPhrases("Great news. I got $1,250,000 today.").map(\.text) ==
            ["Great news.", "I got $1,250,000 today."])
    let prefix = String(repeating: "word ", count: 15)
    let suffix = String(repeating: " after", count: 12)
    for token in ["Dr. Green", "$1,250,000", "https://github.com/marcoieni/parry", String(repeating: "a", count: 48)] {
        let source = prefix + token + suffix
        #expect(SpeechPhrases(source).map(\.text).joined(separator: " ") == source)
        #expect(SpeechPhrases(source).contains { $0.text.contains(token) })
    }
    let unbroken = String(repeating: "x", count: 160)
    #expect(SpeechPhrases(unbroken).allSatisfy { $0.text.count <= 52 })
    #expect(SpeechPhrases("नमस्ते। यह तोता है।").map(\.text) == ["नमस्ते।", "यह तोता है।"])
}

@Test func speechBoundsExpandedInputAndComplexCharacters() {
    for (character, limit) in [("9", 18), ("天", 40)] {
        let token = String(repeating: character, count: 100)
        let parts = SpeechPhrases("Read " + token).map(\.text)
        #expect(parts.first == "Read")
        #expect(parts.dropFirst().allSatisfy { $0.count <= limit })
        #expect(parts.dropFirst().joined() == token)
    }
    let decorated = String(repeating: "a" + String(repeating: "\u{301}", count: 40) + " ", count: 100)
    #expect(SpeechPhrases(decorated).allSatisfy { $0.spokenText.utf8.count <= 4096 })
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

@Test func speechPrefetchDeliversTwoPhrasesInOrderOnlyAfterPlaybackEnds() {
    let phrase = SpeechPhrase(text: "Ready", range: NSRange(location: 0, length: 5))
    var next = SpeechPrefetch<Int>()
    #expect(next.take(playing: false) == nil)
    next.add(.ready(1, phrase))
    #expect(!next.isFull)
    next.add(.ready(2, phrase))
    #expect(next.isFull)
    guard next.take(playing: true) == nil,
          case .ready(1, _) = next.take(playing: false),
          !next.isFull,
          case .ready(2, _) = next.take(playing: false),
          next.take(playing: false) == nil else {
        Issue.record("Prefetched audio must be delivered once and in order, after the current phrase.")
        return
    }
}

@Test func speechPrefetchDeliversTheEndOrAFailureAfterEarlierAudio() {
    let phrase = SpeechPhrase(text: "Ready", range: NSRange(location: 0, length: 5))
    for result in [SpeechResult.completed, .failed] {
        var next = SpeechPrefetch<Int>()
        next.add(.ready(1, phrase))
        next.add(.finished(result))
        #expect(next.isFull)
        guard next.take(playing: true) == nil,
              case .ready(1, _) = next.take(playing: false),
              next.isFull,
              next.take(playing: true) == nil,
              case .finished(result) = next.take(playing: false) else {
            Issue.record("An ending must not interrupt or replace audio that is ready.")
            return
        }
    }
}
