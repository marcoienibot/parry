import AVFoundation
import CoreAudio
import Foundation

public enum SpeechResult: Sendable {
    case completed, empty, failed
}

/// How fast parry can speak, compared to the usual speed of a voice.
public enum SpeechSpeed {
    public static let range = 0.6...2.0
    public static func clamped(_ speed: Double) -> Double { min(range.upperBound, max(range.lowerBound, speed)) }
}

/// Rendering later phrases may finish, or fail, before the current audio ends.
/// Hold each outcome, in order, until playback asks for it.
struct SpeechPrefetch<Audio> {
    enum Outcome {
        case ready(Audio, SpeechPhrase)
        case finished(SpeechResult)
    }
    private var outcomes: [Outcome] = []

    /// One short phrase ends before a long one is rendered, so keep two.
    /// Nothing follows the end of the text or a failure.
    var isFull: Bool {
        if case .finished = outcomes.last { return true }
        return outcomes.count == 2
    }

    mutating func add(_ outcome: Outcome) { outcomes.append(outcome) }

    /// Audio can start during the silence that ends the current phrase.
    /// The end of the text or a failure has to wait for that silence to play.
    mutating func take(speaking: Bool, playing: Bool) -> Outcome? {
        guard !speaking, let outcome = outcomes.first else { return nil }
        if playing, case .finished = outcome { return nil }
        return outcomes.removeFirst()
    }
}

@MainActor
public final class SpeechEngine: NSObject, AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate {
    lazy var synthesizer: AVSpeechSynthesizer = {
        let synth = AVSpeechSynthesizer()
        synth.delegate = self
        return synth
    }()
    /// The part of the text that is spoken now and the one queued after it. Given a very long text
    /// at once, a Mac voice needs seconds to start.
    private var parts: [(utterance: AVSpeechUtterance, start: Int, ranges: SpeechRanges)] = []
    private var text: NSString = ""
    /// Where a reading starts in the text, or the next part for a Mac voice.
    private var position = 0
    /// The words reported last.
    private var spoken = NSRange()
    /// Reads on from there once nobody has asked for another sentence for a moment.
    private var pendingStart: Task<Void, Never>?
    private var provider = SpeechProvider.kokoro
    private var voice: AVSpeechSynthesisVoice?
    /// The voice finishes its word before it continues at a new speed.
    private var isChangingSpeed = false
    private var pendingSpeed: Task<Void, Never>?
    private var onRange: ((NSRange) -> Void)?
    private var completion: ((SpeechResult) -> Void)?

    /// Where a reading plays. macOS moves it to the speakers when headphones disconnect.
    var device: () -> AudioHardwareDevice? = { try? AudioHardwareSystem.shared.defaultOutputDevice }
    private var recent: [(device: AudioHardwareDevice, uid: String?)] = []

    public let files: KokoroFiles
    private let worker: SpeechWorker
    private var session = UUID()
    private var job: (render: SpeechJob, range: NSRange)?
    private var phrases = SpeechPhrases()
    private var next = SpeechPrefetch<AVAudioPlayer>()
    /// The latest audio, so that going back or on by a sentence doesn't have to wait for it again.
    private var rendered: [(phrase: SpeechPhrase, audio: Data)] = []
    /// The current phrase is last. The one before it may still be playing its final silence.
    private(set) var playing: [(audio: AVAudioPlayer, cues: Task<Void, Never>)] = []
    /// When the next voice should start on the audio clock, or nil while it's too early to tell.
    private var due: TimeInterval? = 0
    /// When the current phrase starts on that clock.
    private var start: TimeInterval = 0
    /// Ends when a paused reading goes on or stops.
    private var pauseEnd: Task<Void, Never>?
    private var pausedAt: TimeInterval = 0
    private var speaker = SpeechVoice.kokoro[0]
    private var rate = 1.0
    private var quality = KokoroQuality.full

    public init(files: KokoroFiles = KokoroFiles()) {
        self.files = files
        worker = SpeechWorker(files: files)
        super.init()
    }

    public func voices(for provider: SpeechProvider, startingWith language: String? = nil) -> [SpeechVoice] {
        guard provider == .system else { return SpeechVoice.kokoro }
        guard let language else { return SpeechVoice.installed() }
        // For just "fr", macOS picks a Canadian voice.
        let region = Locale.Language(identifier: language).maximalIdentifier
        return SpeechVoice.installed(for: [region], current: region)
    }

    /// Load Kokoro while the text is still being found. The helper exits when idle, even if nothing is spoken.
    public func prepare(provider: SpeechProvider, quality: KokoroQuality) {
        if provider == .kokoro { worker.prepare(quality: quality) }
    }

    /// Free the memory of a Kokoro model that these settings no longer use. The next reading loads its own.
    public func releaseUnused(provider: SpeechProvider, quality: KokoroQuality) {
        worker.unload(unless: provider == .kokoro ? quality : nil)
    }

    /// Replacing or stopping a request invalidates all its pending callbacks.
    public func stop() {
        session = UUID()
        onRange = nil
        completion = nil
        pauseEnd?.cancel()
        pauseEnd = nil
        silence()
        text = ""
        job?.render.cancel()
        job = nil
        rendered = []
    }

    /// Drops everything that waits to be spoken.
    private func silence() {
        pendingStart?.cancel()
        pendingStart = nil
        pendingSpeed?.cancel()
        if !parts.isEmpty {
            parts = []
            synthesizer.stopSpeaking(at: .immediate)
        }
        for (audio, cues) in playing {
            cues.cancel()
            audio.stop()
        }
        playing = []
        due = 0
        next = SpeechPrefetch()
        phrases = SpeechPhrases()
    }

    public func speak(_ text: String, provider: SpeechProvider, voice: String, speed: Double,
                      quality: KokoroQuality = .full,
                      onRange: @escaping (NSRange) -> Void, completion: @escaping (SpeechResult) -> Void) {
        stop()
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            completion(.empty)
            return
        }
        self.onRange = onRange
        self.completion = completion
        watchOutput()
        rate = SpeechSpeed.clamped(speed)
        self.provider = provider
        self.quality = quality
        self.voice = provider == .kokoro || voice.isEmpty ? nil : AVSpeechSynthesisVoice(identifier: voice)
        speaker = SpeechVoice.kokoro.first { $0.id == voice } ?? SpeechVoice.kokoro[0]
        (self.text, position, spoken) = (text as NSString, 0, NSRange())
        readOn()
    }

    /// Reads on from `position`.
    private func readOn() {
        pendingStart = nil
        switch provider {
        case .system: utter()
        case .kokoro:
            let line = text.lineRange(for: NSRange(location: position, length: 0))
            phrases = SpeechPhrases(text.substring(from: position), language: language, offset: position,
                                    startsLine: position > 0 && line.location == position)
            prefetch()
        }
    }

    private var language: String { String((provider == .kokoro ? speaker.phonemizer : voice?.language ?? "").prefix(2)) }

    private func report(_ words: NSRange) {
        spoken = words
        onRange?(words)
    }

    /// Goes to the next sentence, or back to the start of this one or the one before. A paused reading stays paused.
    public func skip(forward: Bool) {
        guard completion != nil else { return }
        if let part = parts.first, let word = part.ranges.countedWord {
            spoken = NSRange(location: part.start + word.location, length: word.length)
        }
        let text = SpeechPhrases.hidingCitations(in: self.text as String) as NSString
        guard let start = SpeechSentence.start(in: text, from: spoken, forward: forward, language: language) else { return }
        silence()
        position = start
        // Fast presses only read the sentence they end at.
        pendingStart = Task { [weak self] in
            try? await Task.sleep(for: .seconds(0.3))
            while let pause = self?.pauseEnd, !Task.isCancelled { await pause.value }
            if !Task.isCancelled { self?.readOn() }
        }
        // The next press counts from here, also before the voice starts.
        report(SpeechSentence.firstWord(in: text, from: start))
    }

    private func finish(_ result: SpeechResult) {
        let callback = completion
        stop()
        callback?(result)
    }

    /// Stops if a device used in the last second disconnected. After a switch to another one, it's still there.
    /// macOS never keeps using a disconnected device, so the current one doesn't need a check.
    private func checkOutput() {
        // The same headphones have another ID after they come back.
        let current = device().map { (device: $0, uid: try? $0.uid) }
        if recent.contains(where: { $0.uid != current?.uid && (try? $0.device.isAlive) != true }) { return finish(.completed) }
        recent = recent.suffix(9) + [current].compactMap { $0 }
    }

    private func watchOutput() {
        recent = []
        Task { [weak self, session] in
            while let self, self.session == session {
                self.checkOutput()
                try? await Task.sleep(for: .milliseconds(100))
                await self.pauseEnd?.value
            }
        }
    }

    public var isPaused: Bool { pauseEnd != nil }

    /// Keeps the place of the current reading, if there is one.
    public func pause() {
        // Remember the headphones, also when they were chosen just now.
        checkOutput()
        guard completion != nil, !isPaused else { return }
        pauseEnd = Task { try? await Task.sleep(for: .seconds(1e9)) }
        pausedAt = CACurrentMediaTime()
        if !parts.isEmpty { synthesizer.pauseSpeaking(at: .immediate) }
        // After pause(), scheduled audio reports a wrong time and the last 0.1 seconds never finish.
        for (audio, _) in playing.reversed() { audio.stop() }
        // A phrase whose voice has ended could start over. Only silence is left of it.
        playing = due == nil ? playing.suffix(1) : []
    }

    public func resume() {
        // Never go on through the speakers if the headphones are gone.
        checkOutput()
        guard isPaused else { return }
        pauseEnd?.cancel()
        pauseEnd = nil
        guard parts.isEmpty else {
            synthesizer.continueSpeaking()
            return
        }
        // Keep what was left of the silence between two phrases.
        let pause = CACurrentMediaTime() - pausedAt
        due = due.map { $0 + pause }
        start += pause
        if let audio = playing.last?.audio, !begin(audio) { return finish(.failed) }
        playNext()
    }

    /// Changes the speed of the current reading, if there is one. Kokoro follows on its own.
    public func setSpeed(_ speed: Double) {
        rate = SpeechSpeed.clamped(speed)
        guard !parts.isEmpty else { return }
        // A Mac voice keeps its speed, so start another one once the slider rests.
        pendingSpeed?.cancel()
        pendingSpeed = Task { [weak self] in
            try? await Task.sleep(for: .seconds(0.3))
            guard let self, !Task.isCancelled, let part = self.parts.first, !self.isChangingSpeed,
                  !part.ranges.isLost, part.utterance.rate != self.utteranceRate else { return }
            // It reports the next word, then cancels. After the last word, it just finishes.
            // A voice that is still loading would skip the first word, so start it over.
            self.isChangingSpeed = true
            self.synthesizer.stopSpeaking(at: part.ranges.next == nil ? .immediate : .word)
        }
    }

    private var utteranceRate: Float { Self.utteranceRate(at: rate) }

    /// The scale of macOS isn't linear. Twice the default rate is four times as fast.
    /// These factors fit Apple's natural voices on macOS 27.3.
    static func utteranceRate(at speed: Double) -> Float {
        AVSpeechUtteranceDefaultSpeechRate + Float((speed - 1) * (speed < 1 ? 1.14 : 0.17))
    }

    private func utter() {
        isChangingSpeed = false
        while parts.count < 2, position < text.length {
            let end = SpeechRanges.partEnd(in: text, from: position)
            var part = text.substring(with: NSRange(position..<end))[...]
            if position > 0 { part = SpeechRanges.withoutMarks(part) }
            position = end
            guard !part.isEmpty else { continue }
            let ranges = SpeechRanges(String(part), voice: voice?.identifier ?? "", language: voice?.language ?? "")
            let utterance = AVSpeechUtterance(string: ranges.text)
            utterance.voice = voice
            utterance.rate = utteranceRate
            parts.append((utterance, end - part.utf16.count, ranges))
            synthesizer.speak(utterance)
        }
        if parts.isEmpty { finish(.completed) }
    }

    // Render one phrase at a time until two are ready to follow the current one.
    private func prefetch() {
        guard pendingStart == nil, !next.isFull else { return }
        var rest = phrases
        guard var phrase = rest.next() else {
            next.add(.finished(playing.isEmpty ? .empty : .completed))
            playNext()
            return
        }
        if let (phrase, data) = rendered.last(where: { $0.phrase.range == phrase.range }) {
            phrases = rest
            let audio = try? AVAudioPlayer(data: data)
            audio?.enableRate = true
            audio?.prepareToPlay()
            next.add(audio.map { .ready($0, phrase) } ?? .finished(.failed))
            playNext()
            return
        }
        guard job?.range != phrase.range else { return }
        // The reading skipped what is rendered now. Loading Kokoro again is usually faster than waiting for that.
        job?.render.cancel()
        // Kokoro gets less clear at higher speeds and never quite reaches 2×, so the player adds the rest.
        phrase.speed = min(1.6, rate)
        job = (worker.render(phrase.spokenText(for: speaker), voice: speaker, speed: phrase.speed, quality: quality) { [weak self, session, phrase] data in
            guard let self, self.session == session else { return }
            self.job = nil
            var rest = self.phrases
            if let data {
                self.rendered = self.rendered.suffix(7) + [(phrase, data)]
            } else if self.pendingStart == nil, rest.next()?.range == phrase.range {
                self.next.add(.finished(.failed))
                return self.playNext()
            }
            // The reading may have skipped this phrase meanwhile. Then this looks for the one it needs.
            self.prefetch()
        }, phrase.range)
    }

    private func playNext() {
        guard !isPaused else { return }
        switch next.take(speaking: due == nil, playing: !playing.isEmpty) {
        case nil: prefetch()
        case .finished(let result): finish(result)
        case .ready(let audio, let phrase): play(audio, phrase: phrase)
        }
    }

    /// A phrase that isn't ready in time starts as soon as it is.
    private func begin(_ audio: AVAudioPlayer) -> Bool {
        start > audio.deviceCurrentTime ? audio.play(atTime: start) : audio.play()
    }

    private func play(_ audio: AVAudioPlayer, phrase: SpeechPhrase) {
        let timing = SpeechTiming(wav: audio.data ?? Data())
        start = (due ?? 0) - timing.voice.lowerBound
        due = nil
        audio.delegate = self
        guard begin(audio) else {
            finish(.failed)
            return
        }
        var cues: [(time: TimeInterval, range: NSRange?)] = phrase.onsets(for: speaker).map { (timing.time(at: $0.fraction), $0.range) }
        // Schedule the next phrase once this voice ends. Any earlier, and an interruption
        // that only pauses this phrase could make both speak at once.
        cues.append((timing.voice.upperBound, nil))
        playing.append((audio, Task { [weak self, cues] in
            for cue in cues {
                while !Task.isCancelled, audio.currentTime <= cue.time {
                    // Without polling while paused
                    await self?.pauseEnd?.value
                    // The time stays at zero until scheduled audio starts. Another rate would move that start.
                    if audio.currentTime > 0, let rate = self?.rate { audio.rate = Float(rate / phrase.speed) }
                    let left = (cue.time - audio.currentTime) / Double(audio.rate)
                    // Wake up often enough to follow the speed slider.
                    try? await Task.sleep(for: .seconds(min(0.1, max(0.01, left))))
                }
                guard let self, !Task.isCancelled else { return }
                if let range = cue.range {
                    self.report(range)
                } else {
                    let rate = Double(audio.rate)
                    let end = audio.deviceCurrentTime + (timing.voice.upperBound - audio.currentTime) / rate
                    self.due = end + timing.pause(at: phrase.end, speed: self.rate, rate: rate)
                    self.playNext()
                }
            }
        }))
        prefetch()
    }

    nonisolated public func audioPlayerDidFinishPlaying(_ audio: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            guard let index = playing.firstIndex(where: { $0.audio === audio }) else { return }
            playing.remove(at: index).cues.cancel()
            guard flag else { finish(.failed); return }
            if playing.isEmpty { due = due ?? 0 }
            playNext()
        }
    }

    nonisolated public func audioPlayerDecodeErrorDidOccur(_ audio: AVAudioPlayer, error: Error?) {
        Task { @MainActor in if playing.contains(where: { $0.audio === audio }) { finish(.failed) } }
    }

    /// A voice can't be paused right after it was asked to speak, for example at a new speed.
    nonisolated public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart current: AVSpeechUtterance) {
        Task { @MainActor in if isPaused { synthesizer.pauseSpeaking(at: .immediate) } }
    }

    nonisolated public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer,
                                             willSpeakRangeOfSpeechString range: NSRange,
                                             utterance current: AVSpeechUtterance) {
        Task { @MainActor in
            guard parts.first?.utterance === current, let words = parts[0].ranges.words(at: range),
                  !isChangingSpeed else { return }
            report(NSRange(location: parts[0].start + words.location, length: words.length))
        }
    }

    nonisolated public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish current: AVSpeechUtterance) {
        Task { @MainActor in
            guard parts.first?.utterance === current else { return }
            parts.removeFirst()
            // Start the next part over to give it the latest speed. A change on its way would skip its first word.
            if let part = parts.first, isChangingSpeed || part.utterance.rate != utteranceRate {
                position = part.start
                parts = []
                synthesizer.stopSpeaking(at: .immediate)
            }
            utter()
        }
    }

    nonisolated public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel current: AVSpeechUtterance) {
        Task { @MainActor in
            guard let part = parts.first, part.utterance === current else { return }
            guard isChangingSpeed else { finish(.failed); return }
            position = part.start + (part.ranges.next ?? 0)
            parts = []
            utter()
        }
    }
}
