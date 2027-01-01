import AVFoundation
import Testing
@testable import ParryCore

/// Every sentence that “next” finds from the first word on.
private func sentences(_ text: String, language: String = "en") -> [String] {
    let source = text as NSString
    var word = SpeechSentence.firstWord(in: source, from: 0), starts = [0]
    while let start = SpeechSentence.start(in: source, from: word, forward: true, language: language), starts.count < 50 {
        starts.append(start)
        word = SpeechSentence.firstWord(in: source, from: start)
    }
    return zip(starts, starts.dropFirst() + [source.length]).map {
        source.substring(with: NSRange($0..<$1)).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

@Test(arguments: [
    ("en", ["It rained.", "The river rose!", "Was it late?", "Yes."]),
    ("en", ["Mr. Smith met J. K. Rowling, e.g. in May.", "She left at 5.30 p.m. with him..."]),
    ("en", ["“Really?” he asked.", "“We should go.”", "The boat (was it red?) left.", "It cost $5.50!"]),
    ("ja", ["今日は晴れです。", "公園へ行きますか？", "はい！"]), ("zh", ["今天天气很好。", "我们去公园！"]),
    // Foundation doesn't stop before a number.
    ("en", ["Sales grew.", "2025 was a record year.", "Profits followed in 2024.", "“2025 was fine.”", "$5 was enough, see No. 5 and Fig. 2 there."]),
    ("en", ["She turned 18.", "2025 was a good year."]), ("de", ["Es regnete.", "30 Boote kamen an."]),
    ("cs", ["Přišla 3. 10. 2025 večer.", "Odešla 24. 12. 2025.", "Pak spala."]),
    ("en", ["It rained.", "iPhone sales fell.", "“eBay grew,” said Dr. deGrasse, e.g. in iPad sales, incl. iPhone cases.", "(macOS is a system.)", "We slept."]),
    ("de", ["Es gilt für iPad bzw. iPhone.", "eBay wuchs."]),
    ("ar", ["هل أنت هنا؟", "نعم.", "أنا هنا."]), ("ur", ["یہ ایک کتاب ہے۔", "وہ گھر گیا۔"]),
    ("hi", ["डॉ. शर्मा आए।", "आप कैसे हैं?"]), ("es", ["¿Qué?", "¡No!", "La Sra. Gil 🦜 sale."])
])
func sentencesFollowEachOtherInAnyLanguage(language: String, expected: [String]) {
    #expect(sentences(expected.joined(separator: language == "ja" || language == "zh" ? "" : " "), language: language) == expected)
}

@Test(arguments: [
    // A wrapped line, a heading, blank lines, items with and without numbers, and lines that say nothing
    ("The parrot flew\nover the bridge. It\r\nslept.", ["The parrot flew\nover the bridge.", "It\r\nslept."]),
    ("Chapter one\nIt rained.\n\nand rained", ["Chapter one", "It rained.", "and rained"]),
    ("To buy:\n1. Milk\n2) Two eggs\n• Bread\n\n***\n\nDone", ["To buy:", "1. Milk", "2) Two eggs", "• Bread\n\n***", "Done"]),
    // A long line goes on in the next one, unless something ends it or an item follows.
    ("On Friday morning the parrot met the mayor of New\nYork and the governor, and they talked for a while in\n1905 and later. It\nslept.",
     ["On Friday morning the parrot met the mayor of New\nYork and the governor, and they talked for a while in\n1905 and later.", "It\nslept."]),
    ("Der Papagei flog am frühen Morgen über die alte\nBrücke und schlief dort. Danach kam gegen Mittag der Herr Dr.\nGrau.",
     ["Der Papagei flog am frühen Morgen über die alte\nBrücke und schlief dort.", "Danach kam gegen Mittag der Herr Dr.\nGrau."]),
    ("Please buy these things for the parrot on your way home\n- Seeds\n1. Nuts from the shop on the other side of the river\n2. Bread",
     ["Please buy these things for the parrot on your way home", "- Seeds", "1. Nuts from the shop on the other side of the river", "2. Bread"]),
    ("1. Buy 5.\n2. Buy 6.\n3. Go home.", ["1. Buy 5.", "2. Buy 6.", "3. Go home."]),
    ("هل سافر الببغاء الأخضر إلى المدينة القديمة في الصباح؟\nنعم.", ["هل سافر الببغاء الأخضر إلى المدينة القديمة في الصباح؟", "نعم."]),
    ("Der Papagei fragte leise: „Kommst du heute mit zur Brücke?“\nJa.", ["Der Papagei fragte leise: „Kommst du heute mit zur Brücke?“", "Ja."]),
    ("हरा तोता सुबह पुराने पुल के ऊपर से उड़कर नदी के\nपार गया। वह सो गया।", ["हरा तोता सुबह पुराने पुल के ऊपर से उड़कर नदी के\nपार गया।", "वह सो गया।"]),
    ("The harbor closed.[45][46] Seeing this, he left.", ["The harbor closed.", "Seeing this, he left."])
])
func sentencesEndWithTheirParagraphButNotWithALine(text: String, expected: [String]) {
    let text = SpeechPhrases.hidingCitations(in: text)
    #expect(sentences(text) == expected)
}

@Test func goingBackStartsTheSentenceOverUnlessItHasJustBegun() {
    let text = "It rained. The river rose over the old bridge. We slept." as NSString
    func back(from word: String) -> Int? { SpeechSentence.start(in: text, from: text.range(of: word), forward: false, language: "en") }
    let (second, third) = (text.range(of: "The").location, text.range(of: "We").location)
    #expect(["It", "rained"].map(back) == [0, 0])
    #expect(["The", "river", "rose"].map(back) == [0, 0, 0])
    #expect(["over", "bridge"].map(back) == [second, second])
    #expect(["We", "slept"].map(back) == [second, second])
    #expect(SpeechSentence.start(in: text, from: text.range(of: "bridge"), forward: true, language: "en") == third)
    #expect(SpeechSentence.start(in: text, from: text.range(of: "slept"), forward: true, language: "en") == nil)
    let numbers = "Sales grew. 2025 was a record year. We slept." as NSString, year = numbers.range(of: "2025").location
    #expect(["was", "record", "We"].map { SpeechSentence.start(in: numbers, from: numbers.range(of: $0), forward: false, language: "en") } == [0, year, year])
    let names = "We plan to go. iPhone sales fell. eBay grew." as NSString, starts = ["iPhone", "eBay"].map { names.range(of: $0).location }
    #expect(["sales", "eBay", "grew"].map { SpeechSentence.start(in: names, from: names.range(of: $0), forward: false, language: "en") } == [0, starts[0], starts[0]])
    #expect(SpeechSentence.start(in: "", from: NSRange(), forward: false, language: "") == 0)
}

@Test func aSentenceInALongTextIsFoundAtOnce() {
    let line = "The parrot flew over the bridge — “home”. Nobody noticed it.\n\n"
    let text = String(repeating: line, count: 20_000) as NSString, middle = line.utf16.count * 10_000
    let word = NSRange(location: middle + 4, length: 6)
    let time = ContinuousClock().measure {
        #expect(SpeechSentence.start(in: text, from: word, forward: true, language: "en") == middle + (line as NSString).range(of: "Nobody").location)
        #expect(SpeechSentence.start(in: text, from: word, forward: false, language: "en") == middle - (line as NSString).length + (line as NSString).range(of: "Nobody").location)
    }
    #expect(time < .milliseconds(300))
}

@Test func aVoiceThatReportsTheWholeTextStillTellsItsWord() {
    let text = "It is ≠5 degrees. The boat left."
    var ranges = SpeechRanges(text)
    #expect(ranges.countedWord == nil)
    for word in ["It", "is", "5", "degrees", "The", "boat", "left", "left"] {
        _ = ranges.words(at: NSRange(location: 0, length: ranges.text.utf16.count))
        #expect(ranges.countedWord.map((text as NSString).substring) == word)
    }
}

private let story = "It rained all day. The river rose over the bridge. Nobody saw the boat. We slept."

private func words(_ ranges: [NSRange]) -> [String] { ranges.map { (story as NSString).substring(with: $0) } }

@Test @MainActor func skippingWithAMacVoiceReadsOnlyTheSentenceItEndsAt() async throws {
    let engine = SpeechEngine(), voice = SilentSynthesizer()
    engine.synthesizer = voice
    var spoken = [NSRange](), results = [SpeechResult]()
    func say(_ word: String) async {
        let part = voice.queue.last!
        engine.speechSynthesizer(voice, willSpeakRangeOfSpeechString: (part.speechString as NSString).range(of: word), utterance: part)
        await Task { @MainActor in }.value
    }
    engine.skip(forward: true)
    engine.speak(story, provider: .system, voice: "", speed: 1) { spoken.append($0) } completion: { results.append($0) }
    await say("rained")
    let first = voice.queue[0]
    // The voice stops and the highlight moves at once. A late report changes nothing.
    engine.skip(forward: true)
    #expect(voice.stops == [.immediate] && words(spoken) == ["rained", "The"])
    engine.speechSynthesizer(voice, willSpeakRangeOfSpeechString: NSRange(location: 10, length: 3), utterance: first)
    engine.speechSynthesizer(voice, didCancel: first)
    engine.skip(forward: true)
    engine.skip(forward: true)
    engine.skip(forward: false)
    // There's nothing after the last sentence, so it goes on.
    engine.skip(forward: true)
    engine.skip(forward: true)
    #expect(words(spoken) == ["rained", "The", "Nobody", "We", "Nobody", "We"] && voice.queue.count == 1)
    engine.skip(forward: false)
    engine.setSpeed(1.5)
    try #require(try await eventually { voice.queue.count == 2 })
    #expect(voice.queue[1].speechString == "Nobody saw the boat. We slept." && voice.queue[1].rate == SpeechEngine.utteranceRate(at: 1.5))
    #expect(voice.stops == [.immediate])

    // The start of the same sentence, and the one before from there
    await say("boat")
    engine.skip(forward: false)
    #expect(words(spoken.suffix(2)) == ["boat", "Nobody"])
    engine.skip(forward: false)
    engine.skip(forward: false)
    engine.skip(forward: false)
    try #require(try await eventually { voice.queue.count == 3 })
    #expect(voice.queue[2].speechString == story && words(spoken.suffix(3)) == ["The", "It", "It"])

    // While paused, it stays quiet. The latest speed applies when it goes on, also at a word.
    engine.pause()
    engine.skip(forward: true)
    engine.setSpeed(0.8)
    try await Task.sleep(for: .milliseconds(500))
    #expect(engine.isPaused && voice.queue.count == 3 && words(spoken.suffix(1)) == ["The"])
    engine.resume()
    try #require(try await eventually { voice.queue.count == 4 })
    #expect(voice.queue[3].speechString == String(story.dropFirst(19)) && voice.queue[3].rate == SpeechEngine.utteranceRate(at: 0.8))
    #expect(voice.continues == 0)
    await say("river")
    engine.setSpeed(1)
    try #require(try await eventually { voice.stops.last == .word })
    engine.speechSynthesizer(voice, didCancel: voice.queue[3])
    try #require(try await eventually { voice.queue.count == 5 })
    #expect(voice.queue[4].speechString.hasPrefix("river rose") && voice.queue[4].rate == first.rate)

    engine.skip(forward: true)
    engine.stop()
    try await Task.sleep(for: .milliseconds(400))
    #expect(voice.queue.count == 5 && results.isEmpty)
}

@Test @MainActor func skippingPassesOverTheQueryOfAWebAddress() async throws {
    let engine = SpeechEngine(), voice = SilentSynthesizer()
    engine.synthesizer = voice
    let text = "It rained. See https://www.example.com/abc?q=hello&r=1 for more! Then rest." as NSString
    var spoken = [NSRange]()
    engine.speak(text as String, provider: .system, voice: "", speed: 1) { spoken.append($0) } completion: { _ in }
    #expect(voice.queue[0].speechString.split(separator: " ") == ["It", "rained.", "See", "example.com", "for", "more!", "Then", "rest."])
    for forward in [true, true, false] { engine.skip(forward: forward) }
    #expect(spoken.map(text.substring) == ["See", "Then", "See"])
    try #require(try await eventually { voice.queue.count == 2 })
    let report = (voice.queue[1].speechString as NSString).range(of: "example.com")
    engine.speechSynthesizer(voice, willSpeakRangeOfSpeechString: report, utterance: voice.queue[1])
    await Task { @MainActor in }.value
    #expect(spoken.last.map(text.substring) == "example.com")
}

/// Logs what Kokoro should say. The third sentence of the story gets no answer, and the helper dies there once the file “go” exists.
private func storyteller() throws -> FakeHelper {
    try .silent(seconds: 0.8, script: """
    while read voice speed language size; do
        text=$(head -c $size)
        echo "$text" >> asked
        case $text in Nobody*) while [ ! -e go ]; do sleep 0.02; done; exit;;
        esac
        cat reply
    done
    """)
}

@Test(.enabled(if: hasAudioOutput)) @MainActor func skippingWithKokoroReusesWhatItRendered() async throws {
    let helper = try storyteller(), engine = SpeechEngine(files: helper.files)
    defer {
        engine.stop()
        helper.remove()
    }
    var spoken = [NSRange](), results = [SpeechResult]()
    var pauseAt: NSRange?
    engine.speak(story, provider: .kokoro, voice: "", speed: 1) {
        spoken.append($0)
        if $0 == pauseAt { engine.pause() }
    } completion: { results.append($0) }
    try #require(try await eventually { words(spoken).contains("river") })
    let before = spoken.count
    // Neither going back nor going past it waits for the third sentence.
    engine.skip(forward: true)
    engine.skip(forward: false)
    engine.skip(forward: false)
    #expect(words(spoken).dropFirst(before) == ["Nobody", "The", "It"])
    // Pause in the callback so a slow test can't reach the next sentence.
    pauseAt = (story as NSString).range(of: "all")
    try #require(try await eventually { engine.isPaused })
    engine.skip(forward: true)
    try await Task.sleep(for: .milliseconds(500))
    #expect(engine.isPaused && words(spoken).last == "The")
    spoken.removeAll()
    engine.resume()
    engine.setSpeed(1.6)
    try #require(try await eventually { words(spoken).contains("river") })
    engine.skip(forward: true)
    engine.skip(forward: true)
    #expect(try await eventually { !results.isEmpty })
    #expect(results == [.completed] && words(spoken.suffix(3)) == ["We", "We", "slept"])
    let asked = try String(contentsOf: helper.file("asked"), encoding: .utf8).split(separator: "\n")
    #expect(asked == ["It rained all day.", "The river rose over the bridge.", "Nobody saw the boat.", "We slept."])
}

@Test(.enabled(if: hasAudioOutput)) @MainActor func aSkippedSentenceThatFailsDoesNotEndTheReading() async throws {
    let helper = try storyteller(), engine = SpeechEngine(files: helper.files)
    defer {
        engine.stop()
        helper.remove()
    }
    var spoken = [NSRange](), results = [SpeechResult]()
    engine.speak(story, provider: .kokoro, voice: "", speed: 1) { spoken.append($0) } completion: { results.append($0) }
    try #require(try await eventually { words(spoken).contains("river") })
    engine.skip(forward: true)
    engine.skip(forward: true)
    try Data().write(to: helper.file("go"))
    #expect(try await eventually { !results.isEmpty })
    #expect(results == [.completed] && words(spoken.suffix(2)) == ["We", "slept"])
    // One that's needed still ends it.
    engine.speak("Nobody saw the boat.", provider: .kokoro, voice: "", speed: 1) { _ in } completion: { results.append($0) }
    #expect(try await eventually { results.count == 2 })
    #expect(results.last == .failed)
}
