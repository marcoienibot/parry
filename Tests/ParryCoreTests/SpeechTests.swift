import AVFoundation
import CoreAudio
import Testing
@testable import ParryCore
@testable import parry

private func spoken(_ phrase: SpeechPhrase) -> String { phrase.spokenText(for: SpeechVoice.kokoro[0]) }

@Test func speechPhrasesRetainUTF16Offsets() {
    let source = " 💡 Café 👋🏾 can be a little complicated, even in English!\n Oggi è giovedì. 今天的天气很好。"
    let phrases = Array(SpeechPhrases(source))
    #expect(phrases.count == 3)
    for phrase in phrases {
        #expect((source as NSString).substring(with: phrase.range) == phrase.text)
        let marks = phrase.onsets
        #expect(marks.first?.fraction == 0 || phrase.text.hasPrefix("💡")) // Its name comes first.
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
    // Kokoro needs a letter, a number or an emoji that it knows. Mac voices also say symbols and newer emoji.
    let silent = [(SpeechProvider.system, "   ")] + ["   ", ".", " \t…！？。", "🥹", " \u{301}"].map { (.kokoro, $0) }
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
        _ = try SpeechFilter(files: KokoroFiles(contents: .temporaryDirectory.appending(path: UUID().uuidString)))
    }
}

/// A stand-in for the native helper that needs no model. It logs each launch, then runs a
/// shell script in which `$launch` counts from 1 and `reply` answers a request with audio.
/// The script starts in the data folder. `$folder` is the one of the chosen quality.
struct FakeHelper {
    private let contents = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var files: KokoroFiles { KokoroFiles(contents: contents, data: contents.appendingPathComponent("Kokoro")) }
    private var log: URL { file("launches") }
    /// A file beside the ones that the script reads and writes
    func file(_ name: String) -> URL { files.data.appendingPathComponent(name) }

    init(_ script: String, installed: [KokoroQuality] = KokoroQuality.allCases) throws {
        for folder in [files.helper.deletingLastPathComponent(), files.resources, files.data] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        for quality in installed { try install(quality) }
        try Data("""
        #!/bin/sh
        folder=$1 resources=$PWD
        shift
        cd "$folder/.."
        echo "$@" >> launches
        echo $$ > pid
        launch=$(($(wc -l < launches)))
        reply() { read request && printf '\\054\\0\\0\\0' && head -c 44 /dev/zero; }
        \(script)
        """.utf8).write(to: files.helper)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: files.helper.path)
    }

    func install(_ quality: KokoroQuality) throws {
        let folder = files.folder(for: quality)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for file in ["voices.bin", "model.ort", "model.int8.onnx"] { try Data([0]).write(to: folder.appending(path: file)) }
        truncate(folder.appending(path: "voices.bin").path, off_t(KokoroFiles.voicesSize))
    }

    /// The arguments of each launch after the folder, oldest first.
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

    /// Answers every request with a voice and a silence of these lengths.
    /// The voice is just its first and last sample, too short and quiet to hear.
    static func silent(seconds: Double, silence: Double = 0.2, script: String = "while read request; do cat reply; done") throws -> FakeHelper {
        let helper = try FakeHelper(script)
        var samples = [Int16](repeating: 0, count: Int((seconds + silence) * 24_000))
        (samples[0], samples[Int(seconds * 24_000)]) = (328, 328)
        let size = UInt32(samples.count * 2)
        var reply = Data()
        func add(_ values: UInt32...) { for value in values { withUnsafeBytes(of: value.littleEndian) { reply.append(contentsOf: $0) } } }
        add(size + 44)
        reply.append(Data("RIFF".utf8)); add(size + 36)
        reply.append(Data("WAVEfmt ".utf8)); add(16, 0x1_0001, 24_000, 48_000, 0x10_0002)
        reply.append(Data("data".utf8)); add(size)
        reply.append(samples.withUnsafeBytes { Data($0) })
        try reply.write(to: helper.files.data.appendingPathComponent("reply"))
        return helper
    }
}

/// A Mac without an output device, such as some CI runners, can't play even silent audio.
let hasAudioOutput = (try? AudioHardwareSystem.shared.defaultOutputDevice)?.id ?? kAudioObjectUnknown != kAudioObjectUnknown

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
    #expect((await render("Hello.", with: SpeechWorker(files: helper.files)) != nil) == succeeds)
    #expect(helper.launches.count == 2)
}

@Test func speechReplacesAHelperThatDiedWhileIdle() async throws {
    let helper = try FakeHelper("reply")
    defer { helper.remove() }
    let worker = SpeechWorker(files: helper.files)
    #expect(await render("Hello.", with: worker) != nil)
    #expect(await render("Hello again.", with: worker) != nil)
    #expect(helper.launches.count == 2)
}

@Test func speechStartsAFreshHelperAfterACancelledPhrase() async throws {
    let helper = try FakeHelper("[ $launch -eq 1 ] || reply; cat > /dev/null")
    defer { helper.remove() }
    let worker = SpeechWorker(files: helper.files)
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
    let worker = SpeechWorker(files: helper.files)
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
    let worker = SpeechWorker(files: helper.files, idle: 2)
    worker.prepare(quality: .full)
    #expect(try await eventually { helper.isRunning })
    #expect(try await eventually { !helper.isRunning })
    withExtendedLifetime(worker) {}
}

@Test @MainActor func speechStopsWhenItsOutputDeviceDisconnects() async throws {
    let helper = try FakeHelper("cat > /dev/null"), system = AudioHardwareSystem.shared
    let engine = SpeechEngine(files: helper.files)
    defer {
        engine.stop()
        helper.remove()
    }
    // Only this process sees these devices, and nothing plays on them.
    func connect(_ uid: String) throws -> AudioHardwareAggregateDevice {
        try #require(try system.makeAggregateDevice(description: [kAudioAggregateDeviceUIDKey: uid, kAudioAggregateDeviceIsPrivateKey: 1]))
    }
    var devices = try (0..<4).map { _ in try connect(UUID().uuidString) }
    var current = 0, checks = 0, results = [SpeechResult]()
    engine.device = { checks += 1; return devices[current] }
    func use(_ device: Int, for count: Int) async throws {
        current = device
        let end = checks + count
        try #require(try await eventually { checks >= end })
    }
    engine.speak("Hello.", provider: .kokoro, voice: "", speed: 1, onRange: { _ in }, completion: { results.append($0) })
    try await use(0, for: 1)

    // A second after a switch, the last device can go.
    try await use(1, for: 11)
    try system.destroyAggregateDevice(devices[0])
    try await use(1, for: 3)
    #expect(results.isEmpty)

    // macOS can change the device before it reports that the last one is gone.
    try await use(2, for: 1)
    try system.destroyAggregateDevice(devices[1])
    #expect(try await eventually { results == [.completed] })

    // While paused, nothing checks it until the reading goes on. The last device can be new when it pauses.
    engine.speak("Hello.", provider: .kokoro, voice: "", speed: 1, onRange: { _ in }, completion: { results.append($0) })
    try await use(2, for: 1)
    current = 3
    engine.pause()
    let last = checks
    current = 2
    try system.destroyAggregateDevice(devices[3])
    try await Task.sleep(for: .milliseconds(400))
    #expect(checks == last && engine.isPaused)
    engine.resume()
    #expect(results == [.completed, .completed] && !engine.isPaused)

    // The same device can come back during the pause.
    engine.speak("Hello.", provider: .kokoro, voice: "", speed: 1, onRange: { _ in }, completion: { results.append($0) })
    try await use(2, for: 1)
    engine.pause()
    let uid = try devices[2].uid
    try system.destroyAggregateDevice(devices[2])
    devices[2] = try connect(uid)
    engine.resume()
    try await use(2, for: 3)
    #expect(results.count == 2 && !engine.isPaused)
    try system.destroyAggregateDevice(devices[2])
}

/// All tests share this installation. The first run downloads both models into .work, the way the app does.
private let realKokoro = Task {
    let contents = try #require(ProcessInfo.processInfo.environment["PARRY_TEST_CONTENTS"])
    let files = KokoroFiles(contents: URL(filePath: contents), data: URL(filePath: ".work/speech/Kokoro"))
    for quality in KokoroQuality.allCases {
        try await KokoroInstaller(files: files, quality: quality).install { try await $0.download(to: $1) }
    }
    return files
}

/// Opt in by pointing PARRY_TEST_CONTENTS to an app built with prepare-speech.sh.
/// This exercises the real signed binaries without playing audio on the test Mac.
@Test(.enabled(if: ProcessInfo.processInfo.environment["PARRY_TEST_CONTENTS"] != nil),
      arguments: KokoroQuality.allCases)
func speechRendersOfflineWithLanguageAndSpeedChanges(quality: KokoroQuality) async throws {
    let filter = try SpeechFilter(files: await realKokoro.value, quality: quality)
    func render(_ id: String, _ text: String, speed: Double = 1) throws -> Int {
        let voice = try #require(SpeechVoice.kokoro.first { $0.id == id })
        let data = try filter.render(text, voice: voice, speed: speed)
        #expect(data.prefix(4) == Data("RIFF".utf8))
        #expect(data[8..<12] == Data("WAVE".utf8))
        #expect(data.count > 5000)
        #expect(data.dropFirst(44).contains { $0 != 0 })
        let timing = SpeechTiming(wav: data)
        #expect(try abs(timing.duration - AVAudioPlayer(data: data).duration) < 0.001)
        #expect(timing.voice.lowerBound < 0.06)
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
func speechHelperReadsTheRuntimeSettingsForItsModel(quality: KokoroQuality, settings: String) async throws {
    let fixture = try speechContents(without: settings)
    defer { try? FileManager.default.removeItem(at: fixture) }
    let filter = try SpeechFilter(files: KokoroFiles(contents: fixture, data: await realKokoro.value.data), quality: quality)
    #expect(throws: (any Error).self) { try filter.render("Hello.", voice: SpeechVoice.kokoro[0], speed: 1) }
}

/// The footprint leaves out a model that is mapped from disk. A copy alone would exceed this limit.
@Test(.enabled(if: ProcessInfo.processInfo.environment["PARRY_TEST_CONTENTS"] != nil))
func speechMapsTheFullPrecisionModel() async throws {
    let files = try await realKokoro.value
    let (helper, input, output) = (Process(), Pipe(), Pipe())
    helper.executableURL = files.helper
    helper.arguments = [files.folder(for: .full).path]
    helper.currentDirectoryURL = files.resources
    helper.standardInput = input
    helper.standardOutput = output
    helper.standardError = FileHandle.nullDevice
    try helper.run()
    defer { helper.terminate() }
    try input.fileHandleForWriting.write(contentsOf: Data("3 100 en-us 6\nHello.".utf8))
    let size = try #require(try output.fileHandleForReading.read(upToCount: 4))
    try #require(size.count == 4 && size != Data(count: 4), "No speech")
    var usage = rusage_info_v4()
    let result = withUnsafeMutablePointer(to: &usage) {
        $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
            proc_pid_rusage(helper.processIdentifier, RUSAGE_INFO_V4, $0)
        }
    }
    #expect(result == 0)
    #expect(usage.ri_lifetime_max_phys_footprint < 300 << 20)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["PARRY_TEST_CONTENTS"] != nil))
func speechChangingQualityReplacesTheWarmHelper() async throws {
    // Expose only compact weights. A stale helper would incorrectly succeed for full.
    let real = try await realKokoro.value, contents = real.resources.deletingLastPathComponent().deletingLastPathComponent()
    let fixture = KokoroFiles(contents: contents, data: .temporaryDirectory.appending(path: UUID().uuidString))
    try FileManager.default.createDirectory(at: fixture.data, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: fixture.data) }
    try FileManager.default.createSymbolicLink(at: fixture.folder(for: .compact), withDestinationURL: real.folder(for: .compact))
    let worker = SpeechWorker(files: fixture)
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
    let filter = try SpeechFilter(files: await realKokoro.value, quality: quality)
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
    #expect(SpeechPhrases(sentence).map(spoken) == [sentence])
    let sentences = ["Dr. Green arrived.", sentence, "She sat down, opened a book and started to read aloud to her friends."]
    #expect(SpeechPhrases(sentences.joined(separator: " ")).map(\.text) == sentences)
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
    #expect(SpeechPhrases(wrapped).map(spoken) == ["“Are you coming with us today?” she asked quietly."])
    for opening in ["U.S. officials", "U.S. President", "J. K. Rowling", "St. Louis"] {
        var report = SpeechPhrases(opening + " " + String(repeating: "rain ", count: 24))
        #expect(report.next()?.text.hasPrefix(opening) == true)
    }
}

@Test(arguments: [
    ("en", "We followed U.S. officials to Toronto."), ("en", "We traveled to the U.K. last year."),
    ("en", "At 10 a.m. on Friday, we met."), ("en", "The doors open at 9 a.m.\nand close at noon."),
    ("en", "It was made by Acme Inc. in Ohio."), ("en", "Bring pens, paper, etc. for the class."),
    ("en", "The next panel features J. K. Rowling and her coauthor."), ("en", "The author was Jane A. Smith."),
    ("en", "We read “The Hobbit” by J. R. R. Tolkien."), ("en", "They saw Robert F. O'Brien leave."),
    ("en", "For help, see Fig. 3 in the manual."), ("en", "She finished No. 1 in the world."),
    ("en", "The trip takes approx. 5 hours by boat."),
    ("en", "The store closed on Jan. 5 for good."), ("en", "We talked to Sen. Rivera about it."),
    ("en", "The study was led by Dr. He Jiankui."), ("en", "The house belongs to Mr. A. Lee and Dr. Le."),
    ("en", "You should call Dr. A, our GP."), ("en", "We saw John Smith Sr. at noon."),
    ("en", "We invited Mr. and Mrs. de la Cruz."),
    ("es", "Ayer llegó la Sra. García."), ("es", "Ayer llegó el Sr. García."), ("es", "Las tropas de EE. UU. llegaron ayer."),
    ("fr", "Hier, le président a reçu M. Le Goff et M. Dupont."), ("hi", "कल शाम को डॉ. शर्मा आए।"),
    ("it", "Italia: il dott. Rossi ha parlato ieri."), ("it", "Ordine n. 12 per il Sig. Rossi."),
    ("it", "Ha scritto all'avv. Verdi."), ("it", "Lo dice l'art. 3 della legge."), ("pt", "Ontem chegou a Srta. Silva."),
])
func speechKeepsAbbreviationsWithinSentences(language: String, sentence: String) {
    let opening = "💡 It rained all day. "
    let phrases = Array(SpeechPhrases(opening + sentence + " Then we left.", language: language))
    #expect(phrases.map(\.text) == ["💡 It rained all day.", sentence, "Then we left."])
    #expect(phrases.dropFirst().first?.range == NSRange(location: opening.utf16.count, length: sentence.utf16.count))
}

@Test(arguments: [
    ("en", ["He moved to the U.S.", "Then he retired."]), ("en", ["We met at 10 a.m.", "Then we left."]),
    ("en", ["We bought pens, paper, etc.", "Then we left."]), ("en", ["The parcel came from Acme Inc.", "It was empty."]),
    ("en", ["We went with Plan B.", "Then, we left."]), ("en", ["We went with Plan B.", "It's done."]),
    ("en", ["We went with Vitamin D.", "Doctors agree."]), ("en", ["He lives on Main St.", "The house is red."]),
    ("en", ["This happened in World War I.", "Soldiers came home."]), ("en", ["Oranges have vitamin C.", "Doctors like them."]),
    ("en", ["The answer was no.", "20 years later it changed."]), ("en", ["Bake for 30 min.", "2 people can help."]),
    ("en", ["Everyone was there.", "after that we left."]),
    // Words and suffixes that are abbreviations in another language, or with a capital.
    ("en", ["Those are works of art.", "3 are for sale."]), ("en", ["He wore a red cap.", "2 men followed him."]),
    ("en", ["He ate a ripe fig.", "3 minutes later he left."]), ("en", ["The loan has a 5% APR.", "12 months later it rises."]),
    ("en", ["We need one more rep.", "Rest for a minute."]), ("en", ["This is the next gen.", "Apple said so."]),
    ("en", ["I saw John Smith Sr.", "He was late."]), ("en", ["His boss is called M.", "Bond trusts her."]),
    ("es", ["La casa está junto al mar.", "20 personas viven allí."]), ("fr", ["C'est une œuvre d’art.", "3 personnes l'ont achetée."]),
    ("fr", ["Il a raté son vol.", "3 heures plus tard, il est parti."]),
    ("es", ["Los científicos aislaron el gen.", "Luego lo estudiaron."]), ("fr", ["C'est mon prof.", "Il m'a dit non."]),
    ("en", ["I met Kevin B.", "He was kind."]), ("it", ["Ho visto Marco B.", "Il giorno dopo pioveva."]),
    // Labels aren't initials.
    ("en", ["The answer is Option A.", "B. Smith disagrees."]), ("en", ["The choice is Plan M.", "Everyone agrees."]),
    ("fr", ["Nous suivons le Plan M.", "Paul est content."]),
    ("en", ["Your flight leaves from Gate A.", "Please hurry."]), ("en", ["Correct Answer: B.", "Explanation follows below."]),
    ("en", ["We raised a Series A.", "Investors include Ann."]), ("en", ["She drives a Model S.", "Tesla announced a recall."]),
    ("en", ["Please go to Terminal C.", "Passengers must wait."]), ("en", ["Patients had Hepatitis B.", "Doctors treated them."]),
    ("en", ["They sell to Generation Z.", "Brands love it."]), ("en", ["We filed Schedule C.", "Taxpayers must sign."]),
    ("en", ["We follow Annex B.", "Countries may opt out."]),
    ("en", ["He works in Building A.", "Visitors need a pass."]), ("en", ["Take Exit B.", "Turn left."]),
    ("en", ["The meeting is in Room C.", "Please be on time."]), ("en", ["Results are in Panel A.", "Panel B shows controls."]),
    ("en", ["She was sent to Ward A.", "Doctors arrived."]), ("es", ["Está en el Grupo A.", "España juega mañana."]),
    ("es", ["Elegimos la Opción B.", "Parece la mejor."]), ("fr", ["La France est dans le Groupe C.", "Le match est demain."]),
    ("it", ["Gioca ancora in Serie A.", "Roma resta in testa."]), ("it", ["L'Italia è nel Gruppo B.", "Domani gioca."]),
    ("it", ["Bisogna prendere la Vitamina C.", "Bere molta acqua."]), ("it", ["Abbiamo scelto Opzione B.", "Costa meno."]),
    ("pt", ["O Palmeiras joga na Série B.", "Santos também."]), ("pt", ["Escolhemos a Opção B.", "Custa menos."]),
])
func speechStillEndsSentencesAfterSimilarWords(language: String, sentences: [String]) {
    #expect(SpeechPhrases(sentences.joined(separator: " "), language: language).map(\.text) == sentences)
}

@Test func speechLooksAheadOnlyBriefly() {
    // Comparing all these marks takes minutes.
    let marks = String(repeating: "\u{0345}\u{0316}", count: 100_000)
    var phrases = SpeechPhrases("The door closed. a" + marks)
    #expect(phrases.next()?.text == "The door closed.")
}

@Test(arguments: [
    ("3", "Dr. Smith met Mr. Jones and Ms. Rivera.", "Dr Smith met Mr Jones and Miz Rivera."),
    ("3", "“(Dr.\u{A0}Smith) left,” she said.", "“(Dr Smith) left,” she said."),
    ("20", "We heard Jane A. Smith and J. R. R. Tolkien.", "We heard Jane Eh Smith and J R R Tolkien."),
    ("3", "She was No. 1 on Jan. 5, see Fig. 3.", "She was number 1 on Jan 5, see Fig 3."),
    ("3", "I was... confused … and tired.", "I was, confused, and tired."),
    ("3", "We went to St. Louis.", "We went to St Louis."),
    ("3", "The river—wide and\nslow — ran south.", "The river – wide and slow – ran south."),
    ("28", "El Sr. García y la dra. Ruiz.", "El Sr García y la dra Ruiz."),
    ("30", "Il a vu M. Dupont, Jean M. Martin et M. C. Escher.", "Il a vu monsieur Dupont, Jean M Martin et M C Escher."),
    ("30", "Il y a 1\u{202F}234 personnes chez M. Dupont.", "Il y a 1 234 personnes chez monsieur Dupont."),
    ("31", "कल डॉ. शर्मा आए।", "कल डॉक्टर शर्मा आए।"),
    ("35", "Il dott. Rossi e l’avv. Verdi.", "Il dottor Rossi e l’avvocato Verdi."),
    ("35", "Mr. Bean e il dr. House.", "mister Bean e il dottor House."),
    ("42", "O Sr. Silva e a sra. Souza.", "O senhor Silva e a senhora Souza."),
    ("45", "他说：“我……不知道——真的。", "他说：我，不知道，真的。"),
    ("45", "“99”，100张，“7”,“8”，“好”“不好”", "99， 100张，7, 8，好 不好"),
    ("45", "“1”“2”键，共100—200元，1—2—3或￥5 — ￥10万元。", "1 2键，共100—200元，1—2—3或￥5 — ￥10万元。"),
    // Nothing to gain, or not enough to go on.
    ("3", "At 10 a.m. on Friday, use e.g. Python, etc. in the U.S.", nil),
    ("3", "Wait...", nil), ("3", "Really...?", nil), ("3", "Vitamin C. Doctors", nil), ("3", "Main St. The", nil),
    ("3", "She yelled \"No.\" 3 people left.", nil), ("3", "We say \"Dr.\" Smith is in.", nil),
    ("3", "It took 20 ms. Next we measured.", nil), ("28", "Tarda 20 ms. Luego medimos.", nil), ("3", "our prof. Students like it", nil),
    ("3", "We support people with MS. Many live here.", nil), ("30", "C'est mon prof. Elle est là.", nil), ("31", "MR. Sharma आए।", nil),
    ("3", "He lives on Main St. Boston is nice.", nil), ("3", "The 5th St. Subway station is shut.", nil),
    ("45", "勒令：「如果下雨」", "勒令，「如果下雨」"),
    ("45", "提示： 明天见。", "提示， 明天见。"),
    ("45", "他说：等等，比分3：2，时间10：30。", nil),
    ("3", "for i in 1...5 { git diff main...feature }", nil), ("3", "See https://example.com/a...b?q=test", nil),
    ("3", "He said [...] “Well...” and left.", nil), ("3", "Really... ?", nil), ("45", "他说：等等……？", nil),
    ("3", "../a/b – c -- d", nil), ("28", "La Sra. de la Cruz", nil), ("30", "Il a pris le plan M. Ensuite", nil),
    ("35", "Carlo E. Gadda", nil), ("35", "Il dott. è via.", "Il dott. èh via."), ("45", "你好，“世界。", "你好，世界。"),
] as [(String, String, String?)])
func speechRewritesPunctuationOnlyForSynthesis(id: String, source: String, expected: String?) throws {
    let voice = try #require(SpeechVoice.kokoro.first { $0.id == id })
    let phrase = SpeechPhrase(text: source, range: NSRange(location: 0, length: source.utf16.count))
    #expect(phrase.spokenText(for: voice) == expected ?? source)
    #expect(phrase.onsets.allSatisfy { NSMaxRange($0.range) <= source.utf16.count })
}

private func highlighted(_ source: String) -> [String] {
    SpeechPhrases(source).flatMap(\.onsets).map { (source as NSString).substring(with: $0.range) }
}

@Test func speechReadsFullHoursInEnglishClockTimes() {
    let source = "Open from 08:00 to 12:00."
    #expect(SpeechPhrases(source).map(spoken) == ["Open from 8 o'clock to 12 o'clock."])
    #expect(highlighted(source) == ["Open", "from", "08", "00", "to", "12", "00"])
    #expect(SpeechPhrases("At 8:00 or by 9:00").map(spoken) == ["At 8 o'clock or by 9 o'clock"])
    for other in ["2:00 left in the quarter", "Rest 2:00 between sets", "The song lasts 3:00", "an 8:00 mile",
                  "from 10:00 hours to 17:00 hours", "from 8:00 to 10:00 hours", "at 5:00 of the third period",
                  "after 2:00 hrs", "at 3:00 into the recording", "at 8:00 per mile",
                  "8:00 o'clock", "at 8:00 o’clock", "at 8:00 min/km", "at 08:00:15", "at 8:00-10:00", "at 13:00", "3:2"] {
        #expect(SpeechPhrases(other).map(spoken) == [other])
    }
    #expect(SpeechNumber.spoken("at 8:00", in: "en", isCut: (true, false)) == "at 8:00")
    #expect(SpeechNumber.spoken("8:00", in: "en", isCut: (true, false)) == "8:00")
    #expect(SpeechNumber.spoken("at 8:00", in: "en", isCut: (false, true)) == "at 8:00")
    #expect(SpeechNumber.spoken("at 8:00", in: "hi", isCut: (false, false)) == "at 8:00")
}

@Test func speechKeepsEtAlWithTheFollowingVerb() {
    let source = "Smith et al. found the same pattern."
    #expect(SpeechPhrases(source).map(\.text) == [source])
    #expect(highlighted(source) == ["Smith", "et", "al", "found", "the", "same", "pattern"])
    #expect(SpeechPhrases("Smith et al. (2019) agree.").map(spoken) == ["Smith et al (2019) agree."])
    #expect(SpeechPhrases("They asked Smith et al. 3 people responded.").map(\.text)
        == ["They asked Smith et al.", "3 people responded."])
    for end in ["We asked Al.", "See Smith et al."] {
        #expect(SpeechPhrases(end + " They agreed.").map(\.text) == [end, "They agreed."])
    }
}

@Test func speechReadsISOCalendarDatesInEnglish() throws {
    let source = "Meet on 2025-03-04."
    let british = try #require(SpeechVoice.kokoro.first { $0.language == "en-GB" })
    let french = try #require(SpeechVoice.kokoro.first { $0.language == "fr" })
    #expect(SpeechPhrases(source).map(spoken) == ["Meet on March 4th, 20 25."])
    #expect(SpeechPhrases(source).map { $0.spokenText(for: british) } == ["Meet on the 4th of March 20 25."])
    #expect(SpeechPhrases(source).map { $0.spokenText(for: french) } == [source])
    let sentence = "🦜 Rain fell. We met on 2025-03-04 in York."
    let words = SpeechPhrases(sentence).flatMap { $0.onsets(for: british) }
    #expect(words.map { (sentence as NSString).substring(with: $0.range) } == ["Rain", "fell", "We", "met", "on", "2025-03-04", "in", "York"])
    #expect(SpeechPhrases(source).flatMap { $0.onsets(for: french) }.map(\.range) == SpeechPhrases(source).flatMap(\.onsets).map(\.range))
    for (date, expected) in [("2025-03-04", "March 4th, 20 25"), ("(1984-05-01)", "(May 1st, 19 84)"),
                             ("1905-04-03", "April 3rd, 19 oh 5"), ("2024-02-29", "February 29th, 20 24"), ("2099-12-31", "December 31st, 20 99"),
                             ("See (1900-01-01) and 2000-02-29.", "See (January 1st, 19 hundred) and February 29th, 2000.")] {
        #expect(SpeechPhrases(date).map(spoken) == [expected])
    }
    for other in ["1900-02-29", "2025-02-29", "2025-00-01", "2025-04-31", "2025-03-00", "2025-3-4", "1899-12-31", "2100-01-01", "4/3/2025",
                  "2025-03-04T10:15:00Z", "2025-03-04 10:45", "2025-03-04.txt", "https://example.com/2025-03-04", "ID: 2025-03-04",
                  "Model 2025-03-04", "version 2025-03-04", "Product 2025-03-04", "SKU (2025-03-04)", "On 2025-03-04 10:45",
                  "log-2025-03-04", "2025-03-04-12", "date = 2025-03-04", "parse(2025-03-04)", "`2025-03-04`"] {
        #expect(SpeechPhrases(other).map(spoken) == [other])
    }
    for cut in [(true, false), (false, true)] {
        let phrase = SpeechPhrase(text: "2025-03-04", range: NSRange(location: 0, length: 10), isCut: cut)
        #expect(spoken(phrase) == phrase.text)
    }
}

@Test func speechReadsEnglishYearsAndDecades() {
    let source = "It opened in 1889 and closed in 1905."
    #expect(SpeechPhrases(source).map(spoken) == ["It opened in 18 89 and closed in 19 oh 5."])
    #expect(highlighted(source) == ["It", "opened", "in", "1889", "and", "closed", "in", "1905"])
    for (year, expected) in [("1984", "19 84"), ("in 1900", "in 19 hundred"), ("the 1960s", "the 19 sixties"),
                             ("In 2024, we left.", "In 20 24, we left."), ("2000", "2000"), ("2009", "2009")] {
        #expect(SpeechPhrases(year).map(spoken) == [expected])
    }
    #expect(SpeechPhrases("July 4, 1776 was a Thursday.").map(spoken) == ["July 4, 17 76 was a Thursday."])
    #expect(SpeechPhrases("(14 March 1879 – 18 April 1955)").map(spoken) == ["(14 March 18 79 – 18 April 19 55)"])
    #expect(SpeechPhrases("The war (1939–1945).").map(spoken) == ["The war (19 39 to 19 45)."])
    #expect(highlighted("The war (1939–1945).") == ["The", "war", "1939", "1945"])
    #expect(SpeechPhrases("By early 1943, in mid-1944 and late 1945.").map(spoken) == ["By early 19 43, in mid-19 44 and late 19 45."])
    #expect(SpeechPhrases("9 December 1834: the match").map(spoken) == ["9 December 18 34: the match"])
    for other in ["(2048 - 1024)", "(1500 - 1200)", "(1500–1500)", "Divide by 1024:", "Sales rose by 1523 while costs fell",
                  "Sales rose by 1523 that year.", "(1080)", "(1024–2048 bytes)", "July 4, 1500 miles", "May 12, 1500.50",
                  "from 1024 to about 4096 bytes", "from 1024 – 4096 bytes", "in 1250 (USD)"] {
        #expect(SpeechPhrases(other).map(spoken) == [other])
    }
    #expect(highlighted("1984") == ["1984"])
    #expect(highlighted("the 1960s") == ["the", "1960s"])
    let pair = "From 1939 to 1945, in 1889 by Eiffel, July 1976."
    #expect(SpeechPhrases(pair).map(spoken) == ["From 19 39 to 19 45, in 18 89 by Eiffel, July 19 76."])
    #expect(highlighted(pair) == ["From", "1939", "to", "1945", "in", "1889", "by", "Eiffel", "July", "1976"])
    #expect(SpeechPhrases("the 1950s and 1960s, late 1970s").map(spoken) == ["the 19 fifties and 19 sixties, late 19 seventies"])
    #expect(SpeechPhrases("the mid-1960s, 1970s–1980s").map(spoken) == ["the mid-19 sixties, 19 seventies–19 eighties"])
    for link in [" and ", " or ", "–", " - "] {
        #expect(SpeechPhrases("in 1889\(link)1905").map(spoken) == ["in 18 89\(link)19 oh 5"])
    }
    #expect(SpeechPhrases("(1960s), “1970s”").map(spoken) == ["(19 sixties), “19 seventies”"])
    for other in ["Choose from 1024 or 4096 bytes.", "Use 1080 by 1920 pixels.", "Return values in 1080 by 1920 pixels.",
                  "Multiply 1536 by 1024 and round down.", "Choose from 1024 and 4096 bytes.", "from 1024 to 4096 bytes",
                  "Use --timeout=1440s to retry.", "Wait 1200–1440s.", "1000", "1009", "from 1000 to 5000", "1024 is a power of two", "1500 to 2000 people came",
                  "from 1024 to 2048 bytes", "code 1984", "555-1984", "+1 212 555 1984", "1889 miles", "in 1905.25",
                  "at 1905 hours", "in 1250 dollars", "in 1984:30", "in 1984%", "in 1500 2000", "1984-05-01"] {
        let expected = other == "1984-05-01" ? "May 1st, 19 84" : other
        #expect(SpeechPhrases(other).map(spoken) == [expected])
    }
    #expect(SpeechPhrases("in 1500 kg").map(spoken) == ["in 1500 kilograms"])
    #expect(SpeechPhrases("$1984").map(spoken) == ["1984 dollars"])
    #expect(SpeechNumber.spoken("in 1889", in: "it", isCut: (false, false)) == "in 1889")
    #expect(SpeechNumber.spoken("1889", in: "en", isCut: (true, false)) == "1889")
    #expect(SpeechNumber.spoken("in 1889", in: "en", isCut: (false, true)) == "in 1889")
}

@Test func speechReadsRangesOfTimeAndPercentages() throws {
    let source = "Shipping takes 3–5 days and costs 10–15% less."
    #expect(SpeechPhrases(source).map(spoken) == ["Shipping takes 3 to 5 days and costs 10 to 15% less."])
    #expect(highlighted(source) == ["Shipping", "takes", "3", "5", "days", "and", "costs", "10", "15", "less"])
    #expect(SpeechPhrases("3-5 days").map(spoken) == ["3 to 5 days"])
    #expect(SpeechPhrases("Between 10-15%").map(spoken) == ["Between 10 and 15%"])
    #expect(highlighted("3-5 days") == ["3", "5", "days"])
    for (id, source, expected) in [("28", "de 3–5 días", "de 3 a 5 días"), ("30", "10–15 %", "10 à 15 %"),
                                   ("30", "10 – 15 %", "10 – 15 %"),
                                   ("31", "३–५ दिन", "३ से ५ दिन"), ("35", "da 3–5 giorni", "da 3 a 5 giorni"),
                                   ("42", "3–5 dias", "3 a 5 dias"), ("45", "3–5 days", "3–5 days")] {
        let voice = try #require(SpeechVoice.kokoro.first { $0.id == id })
        #expect(SpeechPhrases(source).map { $0.spokenText(for: voice) } == [expected])
        #expect(highlighted(source) == source.split { $0.isWhitespace || "–%".contains($0) }.map(String.init))
    }
    let bracketed = "It takes (3–5 days) or [2–3 weeks]."
    #expect(SpeechPhrases(bracketed).map(spoken) == ["It takes (3 to 5 days) or [2 to 3 weeks]."])
    #expect(highlighted(bracketed) == ["It", "takes", "3", "5", "days", "or", "2", "3", "weeks"])
    #expect(SpeechNumber.spoken("3–5 days", in: "en", isCut: (true, false)) == "3–5 days")
    for (language, source, expected) in [("en", "Between 3–5 days", "Between 3 and 5 days"),
                                          ("es", "entre 3–5 días", "entre 3 y 5 días"), ("es", "3–5 horas", "3 a 5 horas"),
                                          ("fr", "entre 3–5 jours", "entre 3 et 5 jours"), ("fr", "3–5 mois", "3 à 5 mois"),
                                          ("it", "tra 3–5 giorni", "tra 3 e 5 giorni"), ("it", "3–5 anni", "3 a 5 anni"),
                                          ("pt", "entre 3–5 semanas", "entre 3 e 5 semanas"), ("pt", "3–5 anos", "3 a 5 anos"),
                                          ("hi", "३–५ घंटे", "३ से ५ घंटे")] {
        #expect(SpeechNumber.spoken(source, in: language, isCut: (false, false)) == expected)
        #expect(SpeechNumber.spoken(source.replacing("–", with: "-"), in: language, isCut: (false, false)) == expected)
    }
    let cut = String(repeating: "word ", count: 13) + "between (3–5 days) " + String(repeating: "word ", count: 12)
    #expect(SpeechPhrases(cut).map(spoken).last?.hasPrefix("(3–5 days)") == true)
    #expect(SpeechNumber.spoken("[3–5 days]", in: "en", isCut: (true, false)) == "[3–5 days]")
    #expect(SpeechPhrases("Chapter 3—20 minutes").map(spoken) == ["Chapter 3 – 20 minutes"])
    for other in ["Day 3 – 5 hours of hiking", "Module 1 – 45 minutes", "3– 5 days", "3 –5 days",
                  "Won 3–1", "Won 3-1", "3-5 miles", "1.3-5 days", "2-4-5 days", "5−3 days", "1.3–5 days", "9:30–10:15", "3–5 million",
                  "$4 – 5 million", "2–4–5 days", "x = 5-3%2", "100-20%=80", "3"] {
        #expect(SpeechPhrases(other).map(spoken) == [other])
    }
}

@Test func speechReadsSignsBeforeNumbers() throws {
    let source = "p < 0.05 and p > 0.05"
    #expect(SpeechPhrases(source).map(spoken) == ["p less than 0.05 and p greater than 0.05"])
    #expect(highlighted(source) == ["p", "0.05", "and", "p", "0.05"])
    for (id, input, expected) in [
        ("20", "(-5) [<10] >2", "(minus 5) [less than 10] greater than 2"),
        ("28", "De -5 a −2 grados.", "De menos 5 a menos 2 grados."),
        ("30", "−3,5 % et p < 0,05", "moins 3,5 % et p inférieur à 0,05"),
        ("31", "तापमान -५ डिग्री और p > 0.05", "तापमान माइनस ५ डिग्री और p > 0.05"),
        ("31", "चंद्रयान -3 और कोविड -19", "चंद्रयान -3 और कोविड -19"),
        ("31", "कमी -5%", "कमी माइनस 5%"),
        ("31", "p < 0.05", "p < 0.05"),
        ("3", "a[-1]", "a[minus 1]"),
        ("35", "word[-1] e word[1]", "word[meno 1] e word[1]"),
        ("42", "s[:i] e s[i:]", "s[dois pontos i] e s[i dois pontos]"),
        ("3", "day[1] (3:45) [1:2] word[1:20] a[1:]", "day[1] (3:45) [1:2] word[1:20] a[1 colon]"),
        ("35", "p < 0,05", "p minore di 0,05"),
        ("42", "Faz −5 graus e p > 0,05", "Faz menos 5 graus e p maior que 0,05"),
        ("3", "from 1939 -1945", "from 19 39 -19 45"),
        ("3", "p < .05", "p less than 0.05"),
        ("3", "closed at 45.20 (-2.3%)", "closed at 45.20 (minus 2.3%)"),
        ("3", "-5 to -10", "minus 5 to minus 10"),
        ("3", "Overnight lows for January 14\n-5 to -10 degrees.", "Overnight lows for January 14 minus 5 to minus 10 degrees."),
        ("3", "51.5, -0.12", "51.5, minus 0.12"),
        ("3", "Ingredients\n-2 eggs", "Ingredients -2 eggs"),
        ("3", "-5%", "minus 5%"),
        ("3", "We sold\n> 500 units", "We sold > 500 units"),
        ("28", "-2 huevos", "-2 huevos"),
        ("30", "-200 g de farine", "-200 g de farine"),
    ] {
        let voice = try #require(SpeechVoice.kokoro.first { $0.id == id })
        #expect(SpeechPhrases(input).map { $0.spokenText(for: voice) } == [expected])
    }
    for other in ["Home > Blog > 2024 > May", "5% -10% off",
                  "10 -15 minutes", "won 2 -1", "555 -1234", "$5 -10 million", "I <3 you",
                  "> 2020 was a difficult year.", "5-3 1-2 A-5 ->5", "<b>5</b>", "- 5 things", "3–5", "x<5 y>=3",
                  "x << 5", "x == -5", "cmd > 2.txt", "text[1]", "word[-1](url)", "(-3-5)", "if (x < 5) { go() }", "`tail -5 file`"] {
        #expect(SpeechPhrases(other).map(spoken) == [other])
    }
    #expect(SpeechNumber.signs(in: "2025-03-04", language: "en", isCut: (false, false)) == "2025-03-04")
    #expect(SpeechNumber.signs(in: "-1 1/2 cups flour", language: "en", isCut: (false, false)) == "-1 1/2 cups flour")
    #expect(SpeechNumber.signs(in: "-5 °C", language: "es", isCut: (false, false)) == "menos 5 °C")
    #expect(SpeechNumber.signs(in: "-5 °C", language: "hi", isCut: (false, false)) == "माइनस 5 °C")
    #expect(SpeechNumber.signs(in: "-5 °C", language: "es", isCut: (true, false)) == "-5 °C")
    #expect(SpeechNumber.signs(in: "p < 0", language: "en", isCut: (false, true)) == "p < 0")
}

@Test func speechJoinsWordsBrokenAcrossLines() throws {
    let source = "The gov-\r\n  ernment is fine-\ntuning the plan."
    #expect(SpeechPhrases(source).map(spoken) == ["The government is fine- tuning the plan."])
    #expect(highlighted(source) == ["The", "gov", "ernment", "is", "fine", "tuning", "the", "plan"])
    for hyphen in ["-", "\u{2010}", "\u{AD}"] {
        #expect(SpeechPhrases("represen\(hyphen)\ntation").map(spoken) == ["representation"])
    }
    #expect(SpeechPhrases("A well-\nknown task-\nspecific test.").map(spoken) == ["A well- known task- specific test."])
    #expect(SpeechPhrases("pre-\ntraining left-to-\nright").map(spoken) == ["pre- training left-to- right"])
    #expect(SpeechPhrases("X-\nray, 3-\n5 and half-\nFrench.").map(spoken) == ["X- ray, 3- 5 and half- French."])
    #expect(SpeechPhrases("Next-\n\nanother page").map(spoken) == ["Next-", "another page"])
    for (first, last) in [("INFOR", "MATION"), ("東京", "都"), ("विद्या", "लय"), ("معلو", "مات")] {
        let wrapped = first + "\u{AD}\n" + last
        #expect(SpeechPhrases(wrapped).map(spoken) == [first + last])
    }
    #expect(SpeechPhrases("A special-\ned teacher.").map(spoken) == ["A special- ed teacher."])
    for compound in ["present-day", "so-called", "end-user", "sans-serif", "re-signed", "zero-shot"] {
        #expect(SpeechPhrases(compound.replacing("-", with: "-\n")).map(spoken) == [compound.replacing("-", with: "- ")])
    }
    #expect(SpeechPhrases("pre-\nand post-training, two-\nor three-day").map(spoken) == ["pre- and post-training, two- or three-day"])
    for (id, source) in [("30", "allez-\nvous, est-\nce que, vingt-\ndeux"), ("42", "segunda-\nfeira")] {
        let voice = try #require(SpeechVoice.kokoro.first { $0.id == id })
        #expect(SpeechPhrases(source).map { $0.spokenText(for: voice) } == [source.replacing("\n", with: " ")])
        #expect(SpeechPhrases("infor\u{AD}\nmation").map { $0.spokenText(for: voice) } == ["information"])
    }
    let long = String(repeating: "word ", count: 15) + "gov-\nernment " + String(repeating: "word ", count: 12)
    #expect(SpeechPhrases(long).map(spoken).contains { $0.contains("government") })
}

@Test func speechPausesBetweenListItems() throws {
    let source = "1. Open Settings\n2. Click General\n3. Turn on updates"
    #expect(SpeechPhrases(source).map(spoken) == ["1, Open Settings", "2, Click General", "3, Turn on updates"])
    #expect(SpeechPhrases(source).map(\.end) == [.clause, .clause, .word])
    #expect(highlighted(source) == ["1", "Open", "Settings", "2", "Click", "General", "3", "Turn", "on", "updates"])
    let bullets = "• Read this\r\n  • then that\n  • and this"
    #expect(SpeechPhrases(bullets).map(\.text) == ["• Read this", "• then that", "• and this"])
    #expect(SpeechPhrases(bullets).map(\.end) == [.clause, .clause, .word])
    #expect(highlighted(bullets) == ["Read", "this", "then", "that", "and", "this"])
    #expect(SpeechPhrases("1) first\n2) next").map(spoken) == ["1, first", "2, next"])
    #expect(SpeechPhrases("The value is\n3.14 and the year is\n2025.").map(spoken) == ["The value is 3.14 and the year is 2025."])
    let long = "1. Open Settings " + String(repeating: "then scroll down ", count: 8)
    #expect(SpeechPhrases(long).map(spoken).first?.hasPrefix("1, Open Settings") == true)
    #expect(SpeechPhrases("3").map(spoken) == ["3"])
    #expect(SpeechPhrases("See Figure\n2. It shows the result.").map(spoken) == ["See Figure 2.", "It shows the result."])
    #expect(SpeechPhrases("The average age was\n42. Most agree.").map(spoken) == ["The average age was 42.", "Most agree."])
    #expect(SpeechPhrases("(see page\n12) is good").map(spoken) == ["(see page 12) is good"])
    #expect(SpeechPhrases("The DOI is long. 88. hdl:20.500").map(spoken) == ["The DOI is long.", "88. hdl:20.500"])
    let tuple = String(repeating: "word ", count: 14) + "(4, 5) first evaluates " + String(repeating: "x ", count: 30)
    #expect(SpeechPhrases(tuple).map(spoken).last?.hasPrefix("5) first") == true)
    #expect(SpeechPhrases("3. Start\n4. Finish").map(spoken) == ["3, Start", "4, Finish"])
    #expect(SpeechPhrases("\n3. Start\n4. Finish").map(spoken) == ["3, Start", "4, Finish"])
    #expect(SpeechPhrases("1. End.\n\nSee Figure\n2. Next.").map(spoken) == ["1, End.", "See Figure 2.", "Next."])
    #expect(SpeechPhrases("1. Start\n\n2. Go on\n\n3. Finish").map(spoken) == ["1, Start", "2, Go on", "3, Finish"])
    #expect(SpeechPhrases("* first\n* second").map(\.end) == [.clause, .word])
    let mandarin = try #require(SpeechVoice.kokoro.first { $0.id == "45" })
    #expect(SpeechPhrases("See Figure\n1. It shows the pattern.").map(spoken) == ["See Figure 1.", "It shows the pattern."])
    #expect(SpeechPhrases("(see page\n1) is good").map(spoken) == ["(see page 1) is good"])
    #expect(SpeechPhrases("Steps:\n  1. Open Settings.\nThen wait.\n2. Close it.").map(spoken)
        == ["Steps:", "1, Open Settings.", "Then wait.", "2, Close it."])
    #expect(SpeechPhrases("Intro.\n\n1. Start\n2. Finish").map(spoken) == ["Intro.", "1, Start", "2, Finish"])
    #expect(SpeechPhrases("1. End\n\nSee Figure\n2. Next.").map(spoken) == ["1, End", "See Figure 2.", "Next."])
    let value = "该数值为\n1. 其他值均为零。"
    #expect(SpeechPhrases(value).map { $0.spokenText(for: mandarin) }.allSatisfy { !$0.contains("第一") })
    let chinese = "2. 保存2个文件"
    #expect(SpeechPhrases(chinese).map { $0.spokenText(for: mandarin) } == ["第二，保存两个文件"])
    #expect(highlighted(chinese).filter { $0 == "2" }.count == 2)
    // The spaces that a reference mark leaves on a web page don't change what is said.
    #expect(SpeechPhrases("Many\(mark) parrots left in 1905\u{2005}, or later\(mark).").map(spoken) == ["Many parrots left in 19 oh 5, or later."])
    #expect(SpeechPhrases("鹦鹉\(mark)是一种鸟\(mark)，会说话。").map { $0.spokenText(for: mandarin) } == ["鹦鹉是一种鸟，会说话。"])
    for text in ["鹦鹉·是一种鸟。", "鹦鹉·，会说话。"] {
        let onsets = [mark, ""].map { SpeechPhrases(text.replacing("·", with: $0)).flatMap(\.onsets).map(\.fraction) }
        #expect(onsets[0] == onsets[1])
    }
    #expect(!highlighted("鹦鹉\(mark)是一种鸟。").contains(mark))
    for space in [mark, "\u{2005}", ""] {
        #expect(SpeechPhrases("1.\(space)\(space.isEmpty ? " " : "")不要关闭电源。").map { $0.spokenText(for: mandarin) } == ["第一，不要关闭电源。"])
    }
    // Other spaces stay.
    #expect(SpeechPhrases("Rate 5  .5").map(spoken) == ["Rate 5 .5"])
    #expect(SpeechPhrases("1.  不要关闭电源。").map { $0.spokenText(for: mandarin) } == ["第一，不要关闭电源。"])
    #expect(SpeechPhrases("第一章  鹦鹉的历史").map { $0.spokenText(for: mandarin) } == ["第一章 鹦鹉的历史"])
}

@Test func speechReadsEnglishRecipeFractions() {
    let source = "Add 1/2 cup or 1 1/2 cups."
    #expect(SpeechPhrases(source).map(spoken) == ["Add one half cup or 1 and one half cups."])
    #expect(highlighted(source) == ["Add", "1", "2", "cup", "or", "1", "1", "2", "cups"])
    for (input, expected) in [("1/3 cup", "one third cup"), ("2/3 cup", "two thirds cup"), ("3/4 inch", "three quarters inch"),
                              ("a 1/4 cup measure", "a one quarter cup measure"), ("1/4 inch slices", "one quarter inch slices"),
                              ("remaining 1/4 cup butter", "remaining one quarter cup butter")] {
        #expect(SpeechPhrases(input).map(spoken) == [expected])
    }
    for other in ["1/2/2024", "1/2", "24/7", "Won 3/4 games", "1/5 cup", "/1/2 cup", "$5 1/2 million"] {
        #expect(SpeechPhrases(other).map(spoken) == [other])
    }
    #expect(SpeechNumber.spoken("1/2 cup", in: "en", isCut: (true, false)) == "1/2 cup")
    #expect(SpeechNumber.spoken("1/2 cup", in: "hi", isCut: (false, false)) == "1/2 cup")
}

@Test func speechReadsEnglishRomanNumeralsInContext() {
    let source = "Louis XIV lived long before World War II."
    #expect(SpeechPhrases(source).map(spoken) == ["Louis 14 lived long before World War 2."])
    #expect(highlighted(source) == ["Louis", "XIV", "lived", "long", "before", "World", "War", "II"])
    #expect(SpeechPhrases("World War I ended in 1918.").map(spoken) == ["World War 1 ended in 19 18."])
    #expect(SpeechPhrases("Chapter IV, Part II and Act I").map(spoken) == ["Chapter 4, Part 2 and Act 1"])
    #expect(SpeechPhrases("King Henry VIII, King Charles III and Queen Elizabeth II").map(spoken)
        == ["King Henry the eighth, King Charles the third and Queen Elizabeth the second"])
    #expect(SpeechPhrases("The Apple II and Apollo XI").map(spoken) == ["The Apple 2 and Apollo 11"])
    #expect(SpeechPhrases("King Henry IV ruled England.").map(spoken) == ["King Henry the fourth ruled England."])
    let possessives = "World War II’s end and Louis XIV's reign."
    #expect(SpeechPhrases(possessives).map(spoken) == ["World War two’s end and Louis fourteen's reign."])
    #expect(highlighted(possessives) == ["World", "War", "II’s", "end", "and", "Louis", "XIV's", "reign"])
    #expect(SpeechPhrases("King Francis I of France").map(spoken) == ["King Francis the first of France"])
    #expect(SpeechPhrases("Article II of the Constitution").map(spoken) == ["Article 2 of the Constitution"])
    #expect(SpeechPhrases("Panzer III of the Afrika Korps").map(spoken) == ["Panzer 3 of the Afrika Korps"])
    #expect(SpeechPhrases("The Apple II became a hit.").map(spoken) == ["The Apple 2 became a hit."])
    #expect(SpeechPhrases("Type I diabetes, Class I molecules, Book I.").map(spoken)
        == ["Type 1 diabetes, Class 1 molecules, Book 1."])
    let reign = "Queen Elizabeth II’s reign and King Henry VIII's wife."
    #expect(SpeechPhrases(reign).map(spoken) == ["Queen Elizabeth the second’s reign and King Henry the eighth's wife."])
    #expect(highlighted(reign) == ["Queen", "Elizabeth", "II’s", "reign", "and", "King", "Henry", "VIII's", "wife"])
    let cut = String(repeating: "word ", count: 13) + "Every Book I Read " + String(repeating: "word ", count: 12)
    #expect(SpeechPhrases(cut).map(spoken).first?.hasSuffix("Every Book I") == true)
    for other in ["The VI opens a file", "Of all the films about King Kong I prefer the original.", "Every Book I Read", "In Part I agree", "When I left", "When I lived here", "Malcolm X", "Plan V", "The IV drip", "See XML", "File IIII", "Part IIa", "I", "II"] {
        #expect(SpeechPhrases(other).map(spoken) == [other])
    }
    #expect(highlighted("II") == ["II"])
    #expect(SpeechNumber.spoken("Louis XIV", in: "fr", isCut: (false, false)) == "Louis XIV")
}

@Test(arguments: [
    ("3", "great job 🎉🎉🎉", "great job 3 🎉"),
    ("3", "I ❤️ this, ☀️☕!", "I ❤ this, ☀ ☕ !"),
    ("3", "Hi 👋🏾👋🏾 (👩🏽‍💻), ⭐⭐⭐⭐⭐ from me", "Hi 👋 👋 ( 👩‍💻 ), 5 ⭐ from me"),
    ("3", "✅ Done, ❌ Failed, 5 ☕ cups", "✅ Done, ❌ Failed, 5 ☕ cups"),
    ("3", "👍🏽", "👍"),
    ("3", "❗❗❗ Now ❓❓❓", "❗❗❗ Now ❓❓❓"),
    ("3", "1️⃣0️⃣0️⃣0️⃣", "1️⃣0️⃣0️⃣0️⃣"),
    ("45", "很好🎉🎉🎉我爱❤️", "很好 3 🎉 我爱 ❤"),
])
func speechNamesEmojiLikeMacVoices(id: String, source: String, expected: String) throws {
    let voice = try #require(SpeechVoice.kokoro.first { $0.id == id })
    #expect(SpeechPhrases(source).map { $0.spokenText(for: voice) } == [expected])
}

@Test func speechReadsAPhraseOfOnlyEmoji() {
    let phrases = Array(SpeechPhrases("It works well! 👍\n\n★ ✓ 🥹\n\n🏽"))
    #expect(phrases.map(\.text) == ["It works well!", "👍"])
    #expect(phrases.last?.onsets.map(\.range) == [NSRange(location: 15, length: 2)])
    // The name before the first word takes about as long as the words.
    #expect((0.4...0.6).contains(SpeechPhrases("🎉🎉🎉 First task.").flatMap(\.onsets)[0].fraction))
}

@Test func speechSkipsOnlyCitationsAttachedToSentenceEndings() {
    let source = "💡 Most users agree.[12] More details follow.[3][4] Why.[1]"
    let phrases = Array(SpeechPhrases(source))
    #expect(phrases.map(spoken) == ["💡 Most users agree.", "More details follow.", "Why."])
    #expect(phrases.allSatisfy { $0.end == .sentence && (source as NSString).substring(with: $0.range) == $0.text })
    #expect(highlighted(source) == ["Most", "users", "agree", "More", "details", "follow", "Why"])
    var mac = SpeechRanges(source)
    #expect(mac.text == "💡 Most users agree.     More details follow.       Why.   ")
    #expect(mac.text.utf16.count == source.utf16.count)
    for word in ["Most", "agree", "More", "Why"] {
        let report = (mac.text as NSString).range(of: word)
        #expect(mac.words(at: report).map { (source as NSString).substring(with: $0) } == word)
    }
    let cut = String(repeating: "A", count: 43) + ".[12]x"
    #expect(SpeechPhrases(cut).map(\.text).joined() == cut)
    #expect(highlighted(cut).contains("12"))
    #expect(SpeechRanges(cut).text == cut)
    let subscriptCut = String(repeating: "A", count: 51) + "?.[1] next"
    #expect(SpeechPhrases(subscriptCut).map(spoken).joined() == subscriptCut)
    #expect(SpeechPhrases("It matched the Saturn V.[45] Seeing this helped.").map(spoken)
        == ["It matched the Saturn V.", "Seeing this helped."])
    let long = "Most users approved it last week.[137]\n\nControversy erupted in June 1965 when Queen Elizabeth II appointed all four Beatles Members of the Order of the British Empire."
    #expect(SpeechPhrases(long).map(spoken).joined(separator: " ").contains("Queen Elizabeth the second"))
    let cited = "Smith et al.[12] found it in the U.S.[2] and Canada."
    #expect(SpeechPhrases(cited).map(spoken) == ["Smith et al. found it in the U.S. and Canada."])
    #expect(highlighted(cited) == highlighted(cited.replacing(#/\[[0-9]+\]/#, with: "")))
    let list = "1. Open it.[3] Then go.\n2. Close it."
    #expect(SpeechPhrases(list).map(spoken) == ["1, Open it.", "Then go.", "2, Close it."])
    #expect(highlighted(list) == ["1", "Open", "it", "Then", "go", "2", "Close", "it"])
    #expect(SpeechPhrases("1. Open it.[3]\n2. Close it.").map(spoken) == ["1, Open it.", "2, Close it."])
    #expect(SpeechPhrases("He said “yes”.[1] Next.").map(spoken) == ["He said “yes”.", "Next."])
    let items = String(repeating: "a", count: 52) + "Items?[1] next"
    #expect(SpeechPhrases(items).map(spoken).joined() == items)
    #expect(highlighted(items).contains("1"))
    for other in ["matrix?[1][2]", "matrix![1][2]", "Why?[1]", "More details follow![3][4]",
                  "jq '.[1] | .name' records.json", "Ref.[12]", "Refs.[3][4]", "Eq.[3]", "Fig.[2]",
                  "See Eqs.[3][4] for details.", "Réf.[2]", "cf.[12] and e.g.[13] for a review", "Sec.[3]", "Vol.[2]", "No.[1]", "p.[24]", "pp.[24]", "items?.[0]", "items?[0]", "items![0]", "items?.[1]", "items?[1]", "items![1]", "Values.[0]",
                  "Read pair[1], see [12] for details.", "The count was [12].", "Value.[12]x", "[12]", "12"] {
        #expect(SpeechPhrases(other).map(spoken) == [other])
        #expect(SpeechRanges(other).text == other)
    }
    #expect(highlighted("[12]") == ["12"])
}

@Test func speechSkipsPhoneticSpellings() {
    let source = "💡 Lisbon (/ˈlɪzbən/), Lisboa [liʒˈβoɐ] or Python [pi.tɔ̃] is old."
    let phrases = Array(SpeechPhrases(source))
    #expect(phrases.map(spoken) == ["💡 Lisbon ( ), Lisboa or Python is old."])
    #expect(phrases.map(\.text.utf16.count) == [source.utf16.count])
    #expect(highlighted(source) == ["Lisbon", "Lisboa", "or", "Python", "is", "old"])
    let mac = SpeechRanges(source).text as NSString
    #expect(mac.length == source.utf16.count && mac.range(of: "old") == (source as NSString).range(of: "old"))
    #expect(SpeechRanges(String(SpeechRanges.withoutMarks("[ˈlɪzbən] Lisbon is old."))).text == "         Lisbon is old.")
    for other in ["[ˈlɪzbən]", "(/ˈlɪzbən/)", "On 12/24 we studied [ə] and on 12/25 [ɪ].", "Open /Users/Əhməd/Documents now.",
                  "The vowels [ə] and /iː/ are long.", "Open /etc/hosts and /usr/bin/ or a/b [see note]."] {
        #expect(SpeechPhrases(other).map(spoken) == [other])
        #expect(SpeechRanges(other).text == other)
    }
}

@Test func speechReadsMeasurementUnitsInTheVoiceLanguage() throws {
    for (id, input, expected) in [
        ("3", "1 kg, 5kg and 1.25 km.", "1 kilogram, 5 kilograms and 1.25 kilometers."),
        ("20", "25 km/h and 50 mph", "25 kilometres per hour and 50 miles per hour"),
        ("28", "1,5 km y 2 cm", "1,5 kilómetros y 2 centímetros"),
        ("30", "5 kg et 2 mm", "5 kilogrammes et 2 millimètres"),
        ("31", "५ kg", "५ किलोग्राम"),
        ("35", "1 kg e 25 km/h", "un chilogrammo e 25 chilometri orari"),
        ("42", "1 km e 5 kg", "um quilômetro e 5 quilogramas"),
        ("3", "1 ft, 2 ft, 5 mL, 10 ml", "1 foot, 2 feet, 5 milliliters, 10 milliliters"),
        ("3", "1 °C or 34°F", "1 degree Celsius or 34 degrees Fahrenheit"),
        ("3", "0.000125 kg, 1.50 kg", "0.000125 kilograms, 1.50 kilograms"),
        ("3", "5 kg of rice and 65 cm long", "5 kilograms of rice and 65 centimeters long"),
        ("3", "21.5 kg (47.5 lb) of material", "21.5 kilograms (47.5 lb) of material"),
        ("31", "10 km की दौड़", "10 किलोमीटर की दौड़"),
        ("28", "1 mph", "una milla por hora"),
        ("42", "1 mph", "uma milha por hora"),
    ] {
        let voice = try #require(SpeechVoice.kokoro.first { $0.id == id })
        #expect(SpeechPhrases(input).map { $0.spokenText(for: voice) } == [expected])
    }
    #expect(SpeechNumber.measurements(in: "001 kg", locale: "en-US", isCut: (true, false)) == "001 kg")
    for cut in ["120mm", "120km"] {
        #expect(SpeechNumber.measurements(in: cut, locale: "en-US", isCut: (false, true)) == cut)
    }
    #expect(highlighted("5 kg and 25 km/h") == ["5", "kg", "and", "25", "km", "h"])
    #expect(SpeechPhrases("Maroon 5 ft. Cardi B").map(spoken).joined(separator: " ") == "Maroon 5 ft. Cardi B")
    for other in ["her first 10 km race", "35 mm film", "the 9 mm rounds", "40 mph winds", "a 5 kg bag, a 10 km race, a 5 ft wall",
                  "a 10 cm (4 in) sphere", "the 35 km (22 mi) ring road",
                  "5 m, 5 g, 5 l, 5 in", "5K", "A5kg", "5 kg/m²", "1.5 km²", "5 mmHg", "5kg.zip", "1,000 kg",
                  "1 001 kg", "0.0000001 kg", "1.2.3 km", "https://example.com/5kg", "kg and km/h", "5-10 kg"] {
        #expect(SpeechPhrases(other).map(spoken) == [other])
    }
}

@Test func speechRewritesEachLineOnItsOwn() {
    let list = "A. Paris\nB. London\nC. Rome", address = "He lives near St.\nBoston is nice."
    for source in [list, address] {
        let phrase = SpeechPhrase(text: source, range: NSRange(location: 0, length: source.utf16.count))
        #expect(spoken(phrase) == source.replacingOccurrences(of: "\n", with: " "))
    }
}

@Test func speechRewritesLongLeadersWithoutBacktracking() {
    for mark in [".", "…", "...…"] {
        let title = "Contents " + String(repeating: mark, count: 200)
        for source in [title, title + "12", title + " 12"] {
            let phrase = SpeechPhrase(text: source, range: NSRange(location: 0, length: source.utf16.count))
            #expect(spoken(phrase).hasPrefix("Contents"))
            #expect(SpeechPhrases(source).map(spoken).first?.hasPrefix("Contents") == true)
        }
    }
}

@Test func speechSendsTheOriginalWhenARewriteIsTooLong() {
    for start in ["a—b", "$1;a"] {
        let source = start + String(repeating: "\u{301}", count: 2045)
        let phrase = SpeechPhrase(text: source, range: NSRange(location: 0, length: source.utf16.count))
        #expect(spoken(phrase) == source)
    }
}

@Test(arguments: [
    ("3", "It raised $42 million, £5m and €3bn.", "It raised 42 million dollars, 5 million pounds and 3 billion euros."),
    ("3", "He paid $1 for a $5 bill, not $1,234.50.", "He paid 1 dollar for a 5 dollar bill, not 1,234.50 dollars."),
    ("3", "The change is in the $42 million deal.", "The change is in the 42 million dollars deal."),
    ("3", "From $5 million to $10 million, or $5 and 10 cents", "From 5 million dollars to 10 million dollars, or 5 dollars and 10 cents"),
    ("3", "Sizes: $5 $7 $9, or $5 + $1 tax", "Sizes: 5 dollars 7 dollars 9 dollars, or 5 dollars + 1 dollar tax"),
    ("20", "At 10:00 a.m. or 9:05 pm, US$5.", "At 10 a.m. or 9 oh 5 pm, 5 US dollars."),
    ("28", "US$5 mil millones a las 10:30 o a la 1:05.", "5 mil millones de dólares a las 10 30 o a la 1 05."),
    ("28", "Cuesta €1 y £1. Ganó $1 millón o US$1 billón.", "Cuesta un euro y una libra. Ganó un millón de dólares o un billón de dólares."),
    ("30", "De 9h-17h, à 1h, 10h30 ou 10 h 05, vers 21:00.", "De 9 heures-17 heures, à 1 heure, 10 heures 30 ou 10 heures 05, vers 21."),
    ("30", "Voir la vidéo à 3:45, départ à 18:30 h.", "Voir la vidéo à 3 45, départ à 18 30 h."),
    ("31", "₹500 दिए और ₹5 लाख करोड़ मिले, $5 मिलियन और ₹१", "500 रुपये दिए और 5 लाख करोड़ रुपये मिले, 5 मिलियन डॉलर और 1 रुपया"),
    ("35", "Costa $42 milioni o €3 mila, dalle 08:05 all'1:30.", "Costa 42 milioni di dollari o 3 mila euro, dalle 08 05 all'1 30."),
    ("35", "57 000 euro e 1 234 567 abitanti", "57000 euro e 1234567 abitanti"), ("35", "1 000 000 di euro", "1000000 di euro"),
    ("28", "330 000 000 de habitantes", "330000000 de habitantes"),
    ("28", "57 000 euros", "57000 euros"), ("42", "57 000 euros", "57000 euros"),
    ("28", "EN 301 549, +34 932 563 500, 800 938 881", "EN 301 549, +34 932 563 500, 800 938 881"),
    ("35", "EN 301 549, 123 456 7890", "EN 301 549, 123 456 7890"),
    ("35", "Costa €1 e £1. Vale $1 miliardo.", "Costa un euro e una sterlina. Vale un miliardo di dollari."),
    ("42", "R$ 20 às 14:30, R$ 3 bilhões às 2h, £1 às 2:30 h.", "20 reais às 14 30, 3 bilhões de reais às 2 horas, uma libra às 2 30 h."),
    ("42", "No período 2023-2026, venceu por 2-1.", "No período 2023 a 2026, venceu por 2 a 1."),
    ("42", "O placar foi 2-1.", "O placar foi 2 a 1."),
    ("42", "2-1=1, 2023-10-12, 12-10-2023, 2023-2026-9", nil),
    ("42", "A empresa lucrou R$ 1 trilhão no ano.", "A empresa lucrou um trilhão de reais no ano."),
    ("28", "El 1.º de mayo, la 2.ª edición y el 21.º (4.ª).", "El 1º de mayo, la 2ª edición y el 21º (4ª)."),
    ("28", "El 1.er premio (3er piso) es el n.º 5, N°7 o nº 8.", "El primer premio (tercer piso) es el número 5, número 7 o número 8."),
    ("42", "O 1.º de maio, a 2.ª edição e os n.ºs 3 e 4.", "O 1º de maio, a 2ª edição e os números 3 e 4."),
    ("31", "₹1,23,456.75 और १,२७५.९३ किमी, 1,23,456 लोग", "123456.75 रुपये और १२७५.९३ किमी, 1,23,456 लोग"),
    // Shared scales, fractions, currencies that follow, other languages' scales, signs and codes.
    ("3", "We raised $10 to 20 million, $4 – 5 million, or $5, $6 or $7 million.", nil),
    ("3", "Between $5 and $10 million, $2½ million, $5 1/2", nil),
    ("3", "It cost $5 to nearly $10 million, or $5 to as much as 10 million.", nil), ("35", "da €5 fino a €10 milioni", nil), ("31", "₹5 से लेकर 10 लाख रुपये तक", nil),
    ("28", "de $5 a más de $10 millones", nil), ("42", "de R$ 5 a quase R$ 10 milhões", nil),
    ("3", "Grants go from $5 up to $10 million.", nil), ("3", "Pay $5 up front and $10 later.", "Pay 5 dollars up front and 10 dollars later."),
    ("3", "A $5 bill or the $42 million deal", "A 5 dollar bill or the 42 million dollars deal"),
    ("28", "entre $2 y 3 millones, o $1 millón de pesos", nil), ("28", "$500 pesos, $100 MXN o $5 dólares", nil),
    ("31", "₹5 से 10 लाख, ₹500 रुपये, ₹125 रु.", nil), ("3", "$5 dollars, $20 (USD), $5 Canadian dollars", nil),
    ("35", "Margherita 6 €\n4 formaggi 8 €", nil), ("35", "€1 mln, €3 mld, $42 million", nil), ("42", "R$ 1 mi, R$ 3 bi", nil),
    ("3", "A$5, -$5, $5-10, $5–$10, $10-$20 million, $5k-a-year, $5 M, $5.x, €", nil),
    ("3", "x=$5, [$5], $1$2, $2 + 2, https://a.b/?q=$10&r=$5", nil), ("30", "€5 milliards, £1 ou 5 €", nil),
    // Seconds, ranges, ratios, paces and other notations.
    ("3", "[12:35:00 AM] [10:00 AM] 10:30:05 PM, 10:30 a.m., 10:00, 3:2, 2019, 3.14, 1,234, ¥5", nil),
    ("28", "3,5 y 1.234,50 € el 12.05.2019 a las 10:30:15 o 1:500", nil), ("31", "10:30 बजे 3:2", nil),
    ("28", "Sesiones: 16:00 18:30 21:00", nil), ("28", "A las 10:00 20 personas", nil),
    ("30", "https://ex.fr/?t=2:00 ou ?t=2h30", nil),
    ("30", "Courez à 4:30 min/km, 90 km/h, 1,5 h, 10h30min, 10:30h, 1 234,50 €",
          "Courez à 4:30 min/km, 90 kilomètres par heure, 1,5 h, 10h30min, 10:30h, 1 234,50 €"),
    ("28", "El 21.er día, 1.234,50, 40° N y la 1.ᵃ", nil), ("31", "1,2,3 और 10,20,30.5 तथा 1234.50", nil),
    ("31", "98.6,100.4,102.2 और 1,500.00 तथा १,५००.००", nil), ("42", "O 1.er e o 3er", nil),
    ("35", "valori[1:20], 3:2, 10:30-12:00, delle 10:30 200 persone", nil),
    ("45", "I have 3 cats, $5 and 5% in 2019.", nil),
] as [(String, String, String?)])
func speechRewritesOnlyClearNumbers(id: String, source: String, expected: String?) throws {
    let voice = try #require(SpeechVoice.kokoro.first { $0.id == id })
    let phrase = SpeechPhrase(text: source, range: NSRange(location: 0, length: source.utf16.count))
    #expect(phrase.spokenText(for: voice) == expected ?? source.replacingOccurrences(of: "\n", with: " "))
}

@Test(arguments: [
    ("2019年5月3日，2个，第2名，第29届，105人。", "二零一九年五月三日，两个，第二名，第二十九届，一百零五人。"),
    ("今天是2000年1月1日，共有2个人。", "今天是二零零零年一月一日，共有两个人。"),
    ("1900年12月31日，2000年02月29日。", "一九零零年十二月三十一日，二零零零年二月二十九日。"),
    ("2000 年 1 月", "二零零零 年 一 月"), ("2000年1月1日，请拨110。", nil),
    ("有2000年历史", nil), ("1900年", nil), ("2000年1个月", nil), ("2000年代", nil),
    ("08年01月05日，1990年代，90年代，2号，2月。", "零八年一月五日，一九九零年代，九十年代，二号，二月。"),
    ("2024年3月4日上午10:30，气温25°C", "二零二四年三月四日上午十点三十分，气温二十五摄氏度"),
    ("现在是上午10:30，有2个人。", "现在是上午十点三十分，有两个人。"),
    ("下午2：05见，晚上8:00到。", "下午两点零五分见，晚上八点到。"),
    ("3月4日 14:30，10点05分和10时05分。", "三月四日 十四点三十分，十点零五分和十时零五分。"),
    ("中午12:00，凌晨00:05。", "中午十二点，凌晨零点零五分。"),
    ("重2 kg，长5cm，走3km，以60 km/h行驶。", "重两公斤，长五厘米，走三公里，以六十公里每小时行驶。"),
    ("气温25.5 °C，iPhone 15。", "气温二十五点五摄氏度，iPhone 15。"),
    ("比分3:45，有2人。", nil), ("现在是3:45。", nil), ("晚上24:00", nil), ("上午10:60", nil), ("上午10:30:45", nil),
    ("面积3km²，重2kg。", "面积3km²，重两公斤。"),
    ("上午10:30，有2个号码，110。", nil), ("上午10:30，比分3:2，气温25°C。", nil),
    ("1813年8月10日，气温25℃。", "一八一三年八月十日，气温二十五摄氏度。"),
    ("公元1000年和始于1750年的工程", "公元一零零零年和始于一七五零年的工程"),
    ("180 万辆，8.8 英寸，16 核，36歲。", "一百八十 万辆，八点八 英寸，十六 核，三十六歲。"),
    ("2 支球隊，3 萬輛，4 億人。", "两 支球隊，三 萬輛，四 億人。"),
    ("2支球队，2個人，2億人，2世紀。", "两支球队，两個人，两億人，二世紀。"),
    ("超过95%的糖尿病患者患有2型糖尿病。", "超过百分之九十五的糖尿病患者患有二型糖尿病。"),
    ("2號和302號", nil), ("2年級", nil), ("有1500年历史", nil), ("距今1800年", nil),
    ("增长3.5%，2%，10万人，2万，2百，2.5个，100多人。", "增长百分之三点五，百分之二，十万人，两万，二百，二点五个，一百多人。"),
    ("$42万，¥1,234，我有¥100元和$20美元。", "四十二万美元，一千二百三十四元，我有一百元和二十美元。"),
    ("现在只要¥99", "现在只要九十九元"),
    ("iPhone 15有 3 个摄像头，HK$100，5G网快40%。", "iPhone 15有 三 个摄像头，HK$100，5G网快百分之四十。"),
    ("1到3个月，2、3个人，2015到2020年之间。", "一到三个月，两、三个人，二零一五到二零二零年之间。"),
    ("用了2年，1、2个，第 2 名，第1、2名。", "用了两年，一、二个，第 二 名，第一、二名。"),
    ("标价“￥99”，100张票。", "标价九十九元， 一百张票。"),
    ("买了3个苹果、2个梨。", "买了三个苹果、两个梨。"),
    // Never half of the numbers in a phrase.
    ("从1到10，一共有35个。", nil), ("比分是3比2。", nil), ("他有2个号码，110和120。", nil), ("1米8的身高", nil),
    // Shared scales, codes, durations, times and other notations.
    ("预算是￥5至10万元。", nil), ("预算是￥5 至 10万元。", nil), ("预算是￥5至￥10万元。", nil), ("估值为￥5 万元。", nil),
    ("售价￥100 元。", nil), ("总额为$100加元。", nil), ("价格为￥1，500元。", nil), ("票价为￥100—200元。", nil), ("发放“10”“20”元的券。", "发放10 20元的券。"), ("只要¥99起", nil), ("请拨110报警。", nil), ("毕业于985高校。", nil), ("人数达到12后，停止报名。", nil), ("007个", nil),
    ("13812345678号", nil), ("房间302号", nil), ("有1200年历史", nil), ("距今1300年", nil), ("2年级", nil), ("10000000000000001元", nil),
    ("9007199254740993元", nil), ("下午3:45分见。", nil), ("3-5天", nil), ("零下-5度", nil), ("1.2.3版", nil), ("1/3个", nil), ("¥1 234元", nil), ("$5 - 10万", nil),
    ("I have ($5) and 5%.", nil),
] as [(String, String?)])
func speechSpellsOutClearMandarinNumbers(source: String, expected: String?) throws {
    let voice = try #require(SpeechVoice.kokoro.first { $0.language == "zh-CN" })
    let phrase = SpeechPhrase(text: source, range: NSRange(location: 0, length: source.utf16.count))
    #expect(phrase.spokenText(for: voice) == expected ?? source)
}

@Test func speechLeavesACutMandarinTimeAlone() {
    #expect(SpeechMandarin.spoken("上午10:30", isCut: (false, true)) == "上午10:30")
    #expect(SpeechMandarin.spoken("10点05分", isCut: (true, false)) == "10点05分")
}

@Test(arguments: [
    ("3", "At a meeting of the finance committee directors approved a bid of $42 million for a controlling interest in the holding company."),
    ("3", "At a meeting of the finance committee directors approved a bid of $42 to 45 million for a controlling interest in the holding company."),
    ("3", "The cost of the project is expected to increase from $5 to more than $10 million before construction is finished in September."),
    ("3", "The finance committee has now approved a total investment of $5 1/2 million for a controlling interest in the holding company and all of its subsidiaries."),
    ("28", "El Gobierno anunció este martes una nueva inversión de $42 millones de pesos para construir una nueva línea de trenes entre las dos ciudades."),
    ("45", "该公司今天上午在北京举行的新闻发布会上宣布今年将向当地的慈善机构捐赠总计人民币￥5万元用于改善当地学校的教学设施。"),
    ("45", "该公司今天上午在北京举行的新闻发布会上宣布今年将向当地的慈善机构捐赠总计人民币￥52000元用于改善当地学校的教学设施。"),
    ("45", "根据本市最新公布的补贴标准，符合条件的家庭每月可以领取￥1，500元的住房补贴和交通补贴。"),
    ("35", "Pizzeria da Mario\nCapricciosa 9 €\nProsciutto e funghi 12 €\nMargherita 6 €\n4 formaggi 8 €\nDiavola 9 €\nPizza al prosciutto 10 €\nQuattro stagioni 11 €\nPizza vegetariana 8 €"),
])
func speechLeavesAnAmountAtACutAlone(id: String, source: String) throws {
    let voice = try #require(SpeechVoice.kokoro.first { $0.id == id })
    let phrases = Array(SpeechPhrases(source, language: String(voice.phonemizer.prefix(2))))
    #expect(phrases.count > 1)
    #expect(phrases.map { $0.spokenText(for: voice) } == phrases.map { $0.text.replacingOccurrences(of: "\n", with: " ") })
}

@Test func speechRewritesAmountsAwayFromACut() {
    let phrases = Array(SpeechPhrases("""
        The board spent $5 million on offices last year and now wants a mill worth $42 to 45 million \
        without a loan of about £30 million from the bank it has used for years.
        """))
    #expect(phrases.map(spoken) == [
        "The board spent 5 million dollars on offices last year and now wants a mill worth",
        "$42 to 45 million without a loan of about 30 million pounds from the bank it has used for years.",
    ])
    // A long list of numbers without a scale takes no longer.
    let list = "$5 or 1" + String(repeating: ",1", count: 200)
    #expect(spoken(SpeechPhrase(text: list, range: NSRange(location: 0, length: list.utf16.count))).hasPrefix("5 dollars or 1,1"))
}

@Test func speechKeepsAnEllipsisWithinASentence() {
    let sentence = "I was... confused... and tired."
    #expect(SpeechPhrases(sentence + " Then I slept.").map(\.text) == [sentence, "Then I slept."])
    #expect(SpeechPhrases("I don't know... Maybe we can ask.").map(\.text) == ["I don't know...", "Maybe we can ask."])
}

@Test func speechKeepsLengthLimitsAroundAbbreviations() {
    #expect(SpeechPhrases("Choose Option A.\nOption B is shut.").map(\.text) == ["Choose Option A.", "Option B is shut."])
    #expect(SpeechPhrases("I saw John Smith Sr.\nThe guests have arrived.").map(\.text) == ["I saw John Smith Sr.", "The guests have arrived."])
    // A word on the line above isn't a first name.
    #expect(SpeechPhrases("A. Paris\nB. London\nC. Rome").map(\.text) == ["A. Paris\nB.", "London", "C. Rome"])
    let words = Array(repeating: "We saw U.S. officials with Jane A. Smith on Jan. 5 and", count: 6).joined(separator: " ")
    let phrases = SpeechPhrases(words).map(\.text)
    #expect(phrases.joined(separator: " ") == words)
    #expect(phrases.allSatisfy { $0.count <= 120 && !$0.hasSuffix(".") })
}

@Test func speechTellsItalianIsFromAnd() throws {
    let voice = try #require(SpeechVoice.kokoro.first { $0.language == "it" })
    for (source, expected) in [
        ("Roma è bella e grande.", "Roma èh bella e grande."),
        ("È tardi, ma c’è tempo (è presto).", "èh tardi, ma c’èh tempo (èh presto)."),
        ("E' tardi e C'È vento.", "èh tardi e C'èh vento."),
        // eSpeak knows these.
        ("Cos'è? Cioè, com’è fatto e dov'è? Non lo è.", "Cos'è? Cioè, com’è fatto e dov'è? Non lo è."),
        ("La lettera 'e' viene dopo.", "La lettera 'e' viene dopo."),
    ] {
        #expect(SpeechPhrase(text: source, range: NSRange(location: 0, length: source.utf16.count)).spokenText(for: voice) == expected)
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

@Test func speechCutsLongSentencesBeforeASmallWordInsteadOfAfterIt() {
    for (language, first, second) in [
        ("en", "Extraordinarily knowledgeable environmentalists enthusiastically recommended", "a transcontinental transportation infrastructure."),
        ("fr", "Les ingénieurs ont transporté les équipements dans un hangar « provisoire »", "le jour où la première tempête de cet hiver est arrivée."),
        ("en", "Tourists who want to see the lighthouse can walk the first 10 km of the", "mountain trail before the path turns back to the harbour."),
        ("it", "Chi vuole vedere il vecchio faro sulla costa deve camminare per 10 km di un", "sentiero ripido che sale lungo la montagna fino alla cima."),
        ("hi", "भारत के सभी बड़े शहरों में रहने वाले लोग हर दिन सुबह से शाम तक काम करने के लिए", "बहुत दूर तक यात्रा करते हैं और रात को घर लौटते हैं।"),
    ] {
        #expect(SpeechPhrases(first + " " + second, language: language).map(\.text) == [first, second])
    }
    let letters = Array(repeating: "a", count: 100).joined(separator: " ")
    #expect(SpeechPhrases(letters).map(\.text.count) == [79, 119])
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

@Test func speechPausesAtAHyphenBetweenWords() {
    for (source, expected) in [
        ("Rome - the city - is old.", "Rome – the city – is old."), ("He left -- “too late” - at 5.", "He left – “too late” – at 5."),
        ("Chapter 3 - The House", "Chapter 3 – The House"), ("Serie A - Liga (2026) - Roma", "Serie A – Liga (2026) – Roma"), ("Leo -\na cat", "Leo – a cat"),
        ("Eggs\n- two pears - ripe", "Eggs / - two pears – ripe"),
    ] {
        #expect(SpeechPhrases(source).map(spoken).joined(separator: " / ") == expected)
    }
    for other in ["5 - 3", "x - y", "n - 1", "size - 1", "won 5 - 3", "17:32 - 18:45", "- eggs", "swift test -- --list", "a well-known cat",
                  "Then calculate 12 - x = 7.", "12 - x is 7", "2x - y", "size = max - min"] {
        #expect(SpeechPhrases(other).map(spoken) == [other])
    }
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
    let dashes = String(repeating: "—a…", count: 100)
    for source in [decorated, dashes] {
        #expect(SpeechPhrases(source).allSatisfy { spoken($0).utf8.count <= 4096 })
    }
}

@Test func speechRetainsOffsetsAcrossHardWrapsAndZeroWidthSpaces() throws {
    let source = "\u{200B}  Green\r\nparrots fly\nhigh.\n\n\u{200B}Next paragraph."
    let parts = Array(SpeechPhrases(source))
    let first = try #require(parts.first)
    #expect(spoken(first) == "Green parrots fly high.")
    #expect(first.range.location == 3)
    #expect(parts.count == 2)
    for part in parts {
        #expect((source as NSString).substring(with: part.range) == part.text)
    }
    #expect(parts.flatMap(\.onsets).map { (source as NSString).substring(with: $0.range) } ==
            ["Green", "parrots", "fly", "high", "Next", "paragraph"])
}

@Test func speechPrefetchDeliversTwoPhrasesInOrderOnlyAfterTheVoiceStops() {
    let phrase = SpeechPhrase(text: "Ready", range: NSRange(location: 0, length: 5))
    var next = SpeechPrefetch<Int>()
    #expect(next.take(speaking: false, playing: false) == nil)
    next.add(.ready(1, phrase))
    #expect(!next.isFull)
    next.add(.ready(2, phrase))
    #expect(next.isFull)
    guard next.take(speaking: true, playing: true) == nil,
          case .ready(1, _) = next.take(speaking: false, playing: true),
          !next.isFull,
          case .ready(2, _) = next.take(speaking: false, playing: false),
          next.take(speaking: false, playing: false) == nil else {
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
        guard next.take(speaking: true, playing: true) == nil,
              case .ready(1, _) = next.take(speaking: false, playing: false),
              next.isFull,
              // The last voice has stopped, but its audio hasn't.
              next.take(speaking: false, playing: true) == nil,
              case .finished(result) = next.take(speaking: false, playing: false) else {
            Issue.record("An ending must not interrupt or replace audio that is ready.")
            return
        }
    }
}

/// The ranges are what macOS 27.3 reported for Carmit, Majed, Satu and Samantha.
private let macVoiceReports: [(voice: String, text: String, reported: [ClosedRange<Int>], expected: [String])] = [
    ("he-IL.Carmit", "הוא אמר (בוא נלך) הביתה.", [0...2, 4...6, 8...8, 11...11, 13...13, 17...17, 18...19, 23...23],
     ["הוא", "אמר", "(בוא", "(בוא", "נלך)", "הביתה.", "הביתה."]),
    ("ar-001.Maged", "قال \"هيا نذهب\" الآن.", [0...2, 4...4, 7...7, 9...10, 14...14, 15...19], ["قال", "\"هيا", "\"هيا", "نذهب\"", "الآن."]),
    ("fi-FI.Satu", "Aloita luku painamalla kerran ja lopeta painamalla uudelleen.",
     [17...22, 24...27, 29...38, 40...45, 47...48, 50...55, 57...66, 68...77],
     ["Aloita", "luku", "painamalla", "kerran", "ja", "lopeta", "painamalla", "uudelleen."]),
    ("fi-FI.Satu", "Vihreä papukaija lentää meren yllä.", [16...21, 22...31, 32...38, 40...44, 46...51],
     ["Vihreä", "papukaija", "lentää", "meren", "yllä."]),
    ("fi-FI.Satu", "Maksa 12,50 euroa heti.", [17...21, 23...27, 29...33, 35...39], ["Maksa", "12,50", "euroa", "heti."]),
    // The first report starts in the right place.
    ("fi-FI.Satu", "🎉 Onnea uudesta työstä!", [0...17, 19...23, 24...30, 32...40], ["🎉", "Onnea", "uudesta", "työstä!"]),
    ("en-US.Samantha", "He said \"come here\" to me.", [0...1, 3...6, 8...12, 14...18, 20...21, 23...25],
     ["He", "said", "\"come", "here\"", "to", "me."]),
    // Text with reference marks. A period or a comma on its own keeps the word before it.
    ("en-US.Samantha", "The bird sings\(mark). The next one flies.", [0...2, 4...7, 9...13, 17...17, 19...21, 23...26, 28...30, 32...37],
     ["The", "bird", "sings", "The", "next", "one", "flies."]),
    ("he-IL.Carmit", "התוכי\(mark) הוא ציפור ירוקה\(mark), והוא מדבר.", [0...4, 9...11, 13...17, 19...23, 27...27, 29...32, 34...35, 38...38],
     ["התוכי", "הוא", "ציפור", "ירוקה", "והוא", "מדבר.", "מדבר."]),
    ("fi-FI.Satu", "Linnut\(mark) ovat vihreitä. Ne lentävät\(mark), ja laulavat\(mark).",
     [17...21, 26...29, 31...38, 40...41, 43...52, 56...56, 58...59, 61...68, 72...72],
     ["Linnut", "ovat", "vihreitä.", "Ne", "lentävät", "ja", "laulavat"])
]
private let mark = "\u{2005}\u{2005}\u{2005}"

@Test(arguments: macVoiceReports)
func speechHighlightsWholeWordsWithMacVoices(voice: String, text: String, reported: [ClosedRange<Int>], expected: [String]) {
    var ranges = SpeechRanges(text, voice: voice, language: String(voice.prefix(2)))
    #expect(reported.compactMap { ranges.words(at: NSRange($0)) }.map((text as NSString).substring) == expected)
}

@Test func speechSatuDoesNotRescanTheSelectionForEveryWord() {
    let text = String(repeating: "Aloita luku heti. ", count: 50_000)
    var ranges = SpeechRanges(text, voice: "fi-FI.Satu")
    let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
    for _ in 0..<100 { _ = ranges.words(at: NSRange(17...22)) }
    #expect(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start < 100_000_000)
    #expect(!ranges.isLost)
    ranges = SpeechRanges(text + "5 %", voice: "fi-FI.Satu")
    #expect(ranges.words(at: NSRange(17...22)) == NSRange(0...5))
    #expect(ranges.isLost)
}

private let restarts: [(voice: String, text: String, reported: [ClosedRange<Int>], expected: [Int])] = [
    ("he-IL.Carmit", "הוא אמר (בוא נלך) הביתה.", [0...2, 4...6, 8...8, 11...11, 18...19, 23...23], [0, 4, 7, 8, 18, 24]),
    // The space is reported as the first sentence ends.
    ("ar-001.Maged", "هذا كتاب. هذه جملة أخرى.", [0...2, 4...5, 18...18, 19...20], [0, 4, 9, 19]),
    ("fi-FI.Satu", "Maksa 12,50 euroa heti.", [17...21, 23...27], [0, 6]),
    ("zh-CN.Tingting", "他来了。你好", [2...2, 3...3, 4...5], [2, 3, 4])
]

@Test(arguments: restarts)
func speechContinuesFromTheLastReportedWord(voice: String, text: String, reported: [ClosedRange<Int>], expected: [Int]) {
    var ranges = SpeechRanges(text, voice: voice, language: String(voice.prefix(2)))
    #expect(ranges.next == nil)
    for (range, next) in zip(reported, expected) {
        _ = ranges.words(at: NSRange(range))
        #expect(ranges.next == next)
    }
}

@Test func macVoicesGetALongTextInPartsThatEndWhereTheyPause() {
    func parts(_ text: String) -> [String] {
        var parts = [String](), start = 0
        while start < text.utf16.count {
            let end = SpeechRanges.partEnd(in: text as NSString, from: start, limit: 40)
            parts.append((text as NSString).substring(with: NSRange(start..<end)))
            start = end
        }
        return parts
    }
    #expect(parts("A short text.\n\nIt has two parts.") == ["A short text.\n\nIt has two parts."])
    #expect(parts("A heading\r\nIt rained. The river rose.\r\nWe left.") == ["A heading\r\nIt rained. The river rose.\r\n", "We left."])
    #expect(parts("It rained all day. The river rose. Then we left the town.") == ["It rained all day. The river rose. ", "Then we left the town."])
    #expect(parts("今天天气很好，我们打算一起去附近的公园散步。我们打算在今天下午一起去附近的公园散步。") ==
            ["今天天气很好，我们打算一起去附近的公园散步。", "我们打算在今天下午一起去附近的公园散步。"])
    // A line break is only a good place in a text without punctuation.
    #expect(parts("It rained all day\nand the river rose. Then we\nleft the town.") == ["It rained all day\nand the river rose. ", "Then we\nleft the town."])
    #expect(parts("green parrots\nold bridges\nwide rivers\nlong roads") == ["green parrots\nold bridges\nwide rivers\n", "long roads"])
    // Voices don't pause at a line break, so a heading and a short item are parts of their own.
    #expect(parts("We left.\r\nA heading\r\nIt rained.") == ["We left.\r\nA heading\r\n", "It rained."])
    #expect(parts("Buy:\nMilk\nRye bread\nTea") == ["Buy:\nMilk\n", "Rye bread\n", "Tea"])
    #expect(parts("to New\nYork, where Louis\nXIV was.") == ["to New\nYork, where Louis\nXIV was."])
    for number in ["-12345", "$12345", "€ 12345", "2026-12-27", "-.12345", ".12345"] {
        #expect(parts(String(repeating: "wave ", count: 7) + number).last == number)
    }
    for flags in 4...7 {
        let text = "wave wave " + String(repeating: "🇮🇹", count: flags) + "-1234567890"
        #expect(parts(text).allSatisfy { !$0.contains("\u{FFFD}") } && parts(text).joined() == text)
    }
    let words = String(repeating: "wave ", count: 20)
    #expect(parts(words).allSatisfy { $0.hasPrefix("wave") && $0.hasSuffix("wave ") } && parts(words).joined() == words)
    let flags = String(repeating: "🏴󠁧󠁢󠁥󠁮󠁧󠁿", count: 10)
    #expect(parts(flags).count > 1 && parts(flags).joined() == flags)
    #expect(parts(flags).allSatisfy { !$0.contains("\u{FFFD}") && $0.allSatisfy { $0 == "🏴󠁧󠁢󠁥󠁮󠁧󠁿" } })
}

/// Records what a Mac voice would say. The test reports its progress.
final class SilentSynthesizer: AVSpeechSynthesizer {
    var queue = [AVSpeechUtterance]()
    var stops = [AVSpeechBoundary]()
    override func speak(_ utterance: AVSpeechUtterance) { queue.append(utterance) }
    override func stopSpeaking(at boundary: AVSpeechBoundary) -> Bool {
        stops.append(boundary)
        return true
    }
    var pauses = 0, continues = 0
    override func pauseSpeaking(at boundary: AVSpeechBoundary) -> Bool { pauses += 1; return true }
    override func continueSpeaking() -> Bool { continues += 1; return true }
}

@MainActor func silentEngine() -> SpeechEngine {
    let engine = SpeechEngine()
    engine.synthesizer = SilentSynthesizer()
    return engine
}

@Test @MainActor func aPausedMacVoiceStaysQuietUntilItGoesOn() async throws {
    let engine = SpeechEngine(), voice = SilentSynthesizer()
    engine.synthesizer = voice
    var spoken = [NSRange](), results = [SpeechResult]()
    func speak() {
        engine.speak("The parrot flew home.", provider: .system, voice: "", speed: 1) { spoken.append($0) } completion: { results.append($0) }
    }
    func start() async {
        engine.speechSynthesizer(voice, didStart: voice.queue.last!)
        await Task { @MainActor in }.value
    }
    engine.pause()
    #expect(!engine.isPaused)
    speak()
    engine.pause()
    engine.pause()
    #expect(engine.isPaused && voice.pauses == 1)
    // While it loads, a voice can miss the first request.
    await start()
    #expect(voice.pauses == 2)
    engine.resume()
    engine.resume()
    #expect(!engine.isPaused && voice.continues == 1)
    await start()
    #expect(voice.pauses == 2)

    // The new speed counts from the next word on, which a paused voice only reaches after it continues.
    engine.speechSynthesizer(voice, willSpeakRangeOfSpeechString: NSRange(location: 11, length: 4), utterance: voice.queue[0])
    try #require(try await eventually { spoken.count == 1 })
    engine.pause()
    engine.setSpeed(1.5)
    try #require(try await eventually { voice.stops == [.word] })
    #expect(voice.queue.count == 1 && voice.continues == 1)
    engine.speechSynthesizer(voice, didCancel: voice.queue[0])
    try #require(try await eventually { voice.queue.count == 2 })
    #expect(voice.queue[1].speechString == "flew home." && voice.queue[1].rate == SpeechEngine.utteranceRate(at: 1.5))
    await start()
    #expect(voice.pauses == 4)

    engine.stop()
    #expect(!engine.isPaused && results.isEmpty)
    engine.resume()
    #expect(voice.continues == 1)
    speak()
    #expect(!engine.isPaused)
}

@Test(.enabled(if: hasAudioOutput)) @MainActor func aPausedKokoroReadingGoesOnFromTheSamePlace() async throws {
    // Before the first sound, in the silence between two phrases and inside a phrase
    async let start: Void = pausesTwice(after: 0), silence: Void = pausesTwice(after: 2), phrase: Void = pausesTwice(after: 3)
    _ = try await (start, silence, phrase)
}

@Test(.enabled(if: hasAudioOutput)) @MainActor func thePlayerAddsTheSpeedThatKokoroLacks() async throws {
    let helper = try FakeHelper.silent(seconds: 5, script: "while read request; do echo \"$request\" >> asked; cat reply; done")
    let engine = SpeechEngine(files: helper.files)
    defer {
        engine.stop()
        helper.remove()
    }
    engine.speak("It rained.", provider: .kokoro, voice: "", speed: 2) { _ in } completion: { _ in }
    #expect(try await eventually { engine.playing.last?.audio.rate == 1.25 })
    #expect(try String(contentsOf: helper.file("asked"), encoding: .utf8).hasPrefix("3 160 "))
}

@MainActor private func pausesTwice(after words: Int) async throws {
    let helper = try FakeHelper.silent(seconds: 0.4, silence: 0.5)
    let engine = SpeechEngine(files: helper.files)
    defer {
        engine.stop()
        helper.remove()
    }
    let text = "Chapter one\n\nIt rained.\n\nWe slept.", clock = ContinuousClock(), start = clock.now
    var spoken = [Int](), results = [SpeechResult](), paused = Duration.zero
    engine.speak(text, provider: .kokoro, voice: "", speed: 1) { spoken.append($0.location) } completion: { results.append($0) }
    try #require(try await eventually { spoken.count >= words })
    // The rest of the first voice, and some of the silence after it
    if words == 2 { try await Task.sleep(for: .milliseconds(250)) }
    for _ in 0..<2 {
        engine.pause()
        let pause = clock.now
        // Long enough to render a phrase, and for a voice that doesn't wait
        try await Task.sleep(for: .milliseconds(600))
        #expect(engine.isPaused && results.isEmpty, "After \(words) words")
        paused += clock.now - pause
        engine.resume()
    }
    #expect(try await eventually { !results.isEmpty })
    #expect(results == [.completed], "After \(words) words")
    // Three phrases of 0.9 seconds and 0.3 seconds after the first two. A slow Mac only takes longer.
    let length = clock.now - start - paused
    #expect(length > .milliseconds(3250), "After \(words) words")
    // It can also skip a word, but never goes back.
    #expect(spoken.count > words && zip(spoken, spoken.dropFirst()).allSatisfy(<), "After \(words) words")
}

/// Rates at which Samantha and Ava spoke at this speed on macOS 27.3, within 0.05. The length of their audio tells.
@Test(arguments: [(0.6, 0.04...0.06), (0.7, 0.15...0.18), (0.8, 0.26...0.3), (0.9, 0.36...0.4), (1, 0.5...0.5),
                  (1.2, 0.53...0.535), (1.4, 0.56...0.57), (1.5, 0.584...0.5875), (1.6, 0.595...0.605)])
@MainActor func macVoicesSpeakAsFastAsTheSliderSays(speed: Double, measured: ClosedRange<Float>) {
    #expect(measured.contains(SpeechEngine.utteranceRate(at: speed)))
}

@Test @MainActor func macVoicesReadEveryPartOfALongTextAtTheChosenSpeed() async throws {
    let engine = SpeechEngine(), voice = SilentSynthesizer()
    engine.synthesizer = voice
    let paragraph = "The parrot flew over the “old” bridge and followed the river home.\n\n"
    let text = String(repeating: paragraph, count: 2500) as NSString
    var spoken = [NSRange](), results = [SpeechResult]()
    engine.speak(text as String, provider: .system, voice: "", speed: 1) { spoken.append($0) } completion: { results.append($0) }
    /// The engine handles each report on the main actor, in order.
    func finish(_ part: AVSpeechUtterance) async {
        engine.speechSynthesizer(voice, didFinish: part)
        await Task { @MainActor in }.value
    }
    /// A word in a part has to match the same word in the whole text.
    func say(_ word: String, in part: AVSpeechUtterance) async {
        engine.speechSynthesizer(voice, willSpeakRangeOfSpeechString: (part.speechString as NSString).range(of: word), utterance: part)
        await Task { @MainActor in }.value
        #expect(spoken.last.map(text.substring) == word)
    }
    // Only two parts wait in the queue, however long the text is.
    try #require(voice.queue.count == 2)
    #expect(voice.queue.allSatisfy { $0.speechString.utf16.count <= 50_000 && $0.speechString.hasPrefix("The parrot") })
    let (first, second) = (voice.queue[0], voice.queue[1])
    await say("parrot", in: first)
    await finish(first)
    #expect(voice.queue.count == 3)
    await say("bridge", in: second)
    let bridge = try #require(spoken.last).location
    #expect(bridge > first.speechString.utf16.count)

    // Stopping at a word also cancels the next part. Both start over at the new speed.
    engine.setSpeed(1.5)
    try #require(try await eventually { voice.stops == [.word] })
    for part in voice.queue.dropFirst() {
        engine.speechSynthesizer(voice, didCancel: part)
        await finish(part)
    }
    try #require(voice.queue.count == 5)
    #expect(voice.queue[3...].allSatisfy { $0.rate == SpeechEngine.utteranceRate(at: 1.5) })
    await say("river", in: voice.queue[3])
    #expect(try (bridge..<bridge + paragraph.utf16.count).contains(#require(spoken.last).location))

    // The last word of a part ends it before the stop, which would skip the first word of the next one.
    engine.setSpeed(1)
    try #require(try await eventually { voice.stops.count == 2 })
    await finish(voice.queue[3])
    #expect(voice.stops == [.word, .word, .immediate])
    let rest = voice.queue.dropFirst(5)
    #expect(rest.allSatisfy { $0.rate == first.rate } && rest.first?.speechString == voice.queue[4].speechString)

    var index = 5
    while index < voice.queue.count {
        #expect(results.isEmpty)
        await finish(voice.queue[index])
        index += 1
    }
    #expect(results == [.completed])
    #expect((voice.queue[3...3] + voice.queue[5...]).map(\.speechString).joined() == text.substring(from: bridge))
}

@Test(arguments: [(" • .5 mg", ".5 mg"), (", ,5 mg", ",5 mg"), (". 5 mg", "5 mg"), ("... So", "So"), (" −.5", "−.5"), (" …”", "")])
func macVoicesSkipLeadingMarksButKeepNumbers(text: String, spoken: String) {
    #expect(SpeechRanges.withoutMarks(text[...]) == spoken)
}

@Test(arguments: ["en-US.Samantha", "fi-FI.Satu"]) func macVoicesGetAHyphenForAMinusSign(voice: String) {
    #expect(SpeechRanges("🦜 It is −5 – or 10 − 5.", voice: voice).text.hasPrefix("🦜 It is -5 – or 10 - 5."))
}

@Test func macVoicesFollowWordsThroughMathSigns() {
    let source = "🦜 5≠∞. Next ∕ ∗ ∙ ∣ − ≤ ≥ ±." as NSString
    var ranges = SpeechRanges(source as String)
    #expect(ranges.text == "🦜 5!=infinity. Next / * · | - ≤ ≥ ±.")
    for (spoken, original) in [("!=", "≠"), ("fin", "∞"), ("5!=infinity", "5≠∞"), ("Next", "Next"), ("±", "±")] {
        let report = (ranges.text as NSString).range(of: spoken)
        #expect(ranges.words(at: report) == source.range(of: original))
        #expect(ranges.next == source.range(of: original).location)
    }
    var satu = SpeechRanges("∞ on suuri", voice: "fi-FI.Satu")
    #expect(satu.words(at: NSRange(26...27)) == NSRange(2...3))
}

@Test @MainActor func macVoicesChangeTheirSpeedAfterAMinusSign() async throws {
    let engine = SpeechEngine(), voice = SilentSynthesizer()
    engine.synthesizer = voice
    let text = "Snow 🦜 −5 degrees now. 10 − 5 is five." as NSString
    var spoken = [String]()
    engine.speak(text as String, provider: .system, voice: "", speed: 1) { spoken.append(text.substring(with: $0)) } completion: { _ in }
    let part = voice.queue[0]
    // The words are where they were, so the highlight finds them.
    for word in ["-5", "degrees", "- "] {
        engine.speechSynthesizer(voice, willSpeakRangeOfSpeechString: (part.speechString as NSString).range(of: word), utterance: part)
    }
    #expect(try await eventually { spoken == ["−5", "degrees", "− "] })
    engine.setSpeed(1.5)
    #expect(try await eventually { voice.stops == [.word] })
}

@Test @MainActor func macVoicesStartThePartThatFollowsAtTheLatestSpeed() async throws {
    let engine = SpeechEngine(), voice = SilentSynthesizer()
    engine.synthesizer = voice
    let line = "• · — .5 parrots flew home at ≠5 degrees.\n"
    engine.speak(String(repeating: line, count: 6000), provider: .system, voice: "", speed: 1) { _ in } completion: { _ in }
    try #require(voice.queue.count == 2)
    #expect(voice.queue[1].speechString.hasPrefix(".5 parrots"))
    let rate = voice.queue[0].rate
    // Simulate a voice that can't tell where to continue at a new speed.
    engine.speechSynthesizer(voice, willSpeakRangeOfSpeechString: NSRange(location: 0, length: voice.queue[0].speechString.utf16.count),
                             utterance: voice.queue[0])
    engine.setSpeed(1.5)
    try await Task.sleep(for: .milliseconds(500))
    #expect(voice.stops.isEmpty)
    engine.speechSynthesizer(voice, didFinish: voice.queue[0])
    try #require(try await eventually { voice.queue.count == 4 })
    #expect(voice.queue[2].speechString == voice.queue[1].speechString)
    #expect(voice.queue[2...].allSatisfy { $0.rate == SpeechEngine.utteranceRate(at: 1.5) })
    // The part that waits keeps the last speed until the one before it ends.
    engine.setSpeed(1)
    engine.speechSynthesizer(voice, didFinish: voice.queue[2])
    try #require(try await eventually { voice.queue.count == 6 })
    #expect(voice.queue[4].speechString == voice.queue[3].speechString)
    #expect(voice.queue[4...].allSatisfy { $0.rate == rate })
}

@Test func speechRecordsWhereEachPhraseEnds() {
    let clause = "After the rain stopped, we crossed the river and walked into town,"
    let words = "the children climbed the narrow stairs to the top of the hill and " + String(repeating: "wave ", count: 20)
    #expect(SpeechPhrases(clause + " " + words + "goodbye.").map(\.end) == [.clause, .word, .sentence])
    #expect(SpeechPhrases("Chapter one\n\nIt was late.").map(\.end) == [.sentence, .sentence])
    #expect(SpeechPhrases("“Are you coming with us today?”\n\nNobody (it seemed) replied.").map(\.end) == [.sentence, .sentence])
    let chinese = ["天气真好，", "我们一起去附近的超市买一些新鲜水果然后沿着河边的小路慢慢走回家给大家准备午饭吧。"]
    #expect(SpeechPhrases(chinese.joined()).map(\.end) == [.clause, .sentence])
}

@Test func speechPausesAfterShortLines() {
    let source = "Read me:\r\nGetting started\r\nParrots can copy what other people\r\nsay to them.\r\nMilk 🥛\r\n“Rye bread”\r\nÉclairs"
    let phrases = Array(SpeechPhrases(source))
    #expect(phrases.map(spoken) == ["Read me: Getting started", "Parrots can copy what other people say to them.", "Milk 🥛", "“Rye bread”", "Éclairs"])
    #expect(phrases.map(\.end) == [.clause, .sentence, .clause, .clause, .word])
    #expect(highlighted(source).suffix(4) == ["Milk", "Rye", "bread", "Éclairs"])
    // In a wrapped text, a line is only short if the next word didn't fit.
    for wrapped in ["We flew from Rome to New\nYork and took the train to\nBoston with John and\nElizabeth-Charlotte.",
                    "It was a\ngreen bird", "See Figure\n2 for the hours.", "Hello,\nWorld War\nII ended.", "It cost:\n€5\nMillion"] {
        #expect(SpeechPhrases(wrapped, startsLine: true).map(\.text) == [wrapped])
    }
    // It's the end of a longer line if the reading starts at the word under the pointer.
    #expect(SpeechPhrases("to New\nYork and took the train").map(\.text) == ["to New\nYork and took the train"])
    #expect(SpeechPhrases("Milk\nEggs", startsLine: true).map(\.text) == ["Milk", "Eggs"])
}

/// 24 kHz samples, given as (seconds, level) runs, after an empty header.
private func wav(_ runs: (Double, Int16)...) -> Data {
    let samples = runs.flatMap { run in (0..<Int(run.0 * 24000)).map { $0.isMultiple(of: 2) ? run.1 : -run.1 } }
    return Data(count: 44) + samples.withUnsafeBytes { Data($0) }
}

@Test func speechTimingFindsTheVoiceBetweenQuietEdges() {
    let timing = SpeechTiming(wav: wav((0.25, 0), (0.25, 9000), (0.5, 0), (0.25, 400), (0.25, 200)))
    #expect(timing.duration == 1.5)
    #expect(timing.voice == 0.25...1.25)
    let silent = SpeechTiming(wav: wav((0.5, 200)))
    #expect(silent.voice == 0...0.5)
    #expect(SpeechTiming(wav: Data(count: 44)).voice == 0...0)
    #expect(SpeechTiming(wav: Data()).duration == 0)
}

@Test func speechPausesByTheKindOfBreakAndTheSpeed() {
    let timing = SpeechTiming(wav: wav((0.25, 0), (1, 9000), (0.25, 0)))
    #expect(timing.pause(at: .word, speed: 1) == 0.08)
    #expect(timing.pause(at: .clause, speed: 1) == 0.2)
    #expect(abs(timing.pause(at: .sentence, speed: 1) - 0.55) < 0.001)
    // The silence at the end of the audio shortens when it plays faster.
    #expect(abs(timing.pause(at: .sentence, speed: 1.25, rate: 1.25) - 0.5) < 0.001)
    #expect(timing.pause(at: .clause, speed: 1.6) < 0.2)
    #expect(timing.pause(at: .word, speed: 0.6) > 0.08)
    // Leave room for soft consonants even at full speed.
    #expect(timing.pause(at: .word, speed: 1.6) == 0.06)
}

@Test func speechSpreadsWordsOverTheVoiceOnly() {
    let timing = SpeechTiming(wav: wav((0.25, 0), (1, 9000), (0.5, 0)))
    #expect(timing.time(at: 0) == 0.25)
    #expect(timing.time(at: 0.5) == 0.75)
    #expect(timing.time(at: 1) == 1.25)

    func fractions(_ text: String) -> [Double] {
        SpeechPhrase(text: text, range: NSRange(location: 0, length: text.utf16.count)).onsets.map(\.fraction)
    }
    // Nobody speaks after the last word. Punctuation counts only between words.
    #expect(fractions("Bring water") == [0, 0.5])
    #expect(fractions("Bring water.") == [0, 0.5])
    #expect(fractions("Bring, water.")[1] > 0.5)
    for hyphen in ["-", "\u{2010}", "\u{2011}"] {
        #expect(fractions("well\(hyphen)known bird") == fractions("well known bird"))
    }
    #expect(fractions("In 1932 we")[2] > fractions("In rain we")[2])
    #expect(fractions("१९३२ में")[1] > 0.8)
    #expect(fractions("一起去公园") == fractions("大家去公园"))
    #expect(fractions("2026年去")[1] < 0.75)
}
