import AVFoundation
import CoreAudio
import Foundation

public enum SpeechResult: Sendable {
    case completed, empty, failed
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
    /// Where the next part starts in the text.
    private var position = 0
    private var voice: AVSpeechSynthesisVoice?
    /// The voice finishes its word before it continues at a new speed.
    private var isChangingSpeed = false
    private var pendingSpeed: Task<Void, Never>?
    private var onRange: ((NSRange) -> Void)?
    private var completion: ((SpeechResult) -> Void)?

    /// Where a reading plays. macOS moves it to the speakers when headphones disconnect.
    var device: () -> AudioHardwareDevice? = { try? AudioHardwareSystem.shared.defaultOutputDevice }

    private let worker: SpeechWorker
    private var session = UUID()
    private var job: SpeechJob?
    private var phrases = SpeechPhrases()
    private var next = SpeechPrefetch<AVAudioPlayer>()
    /// The current phrase is last. The one before it may still be playing its final silence.
    private var playing: [(audio: AVAudioPlayer, cues: Task<Void, Never>)] = []
    /// When the next voice should start on the audio clock, or nil while it's too early to tell.
    private var due: TimeInterval? = 0
    private var speaker = SpeechVoice.kokoro[0]
    private var rate = 1.0
    private var quality = KokoroQuality.full

    public init(contents: URL = Bundle.main.bundleURL.appendingPathComponent("Contents")) {
        worker = SpeechWorker(contents: contents)
        super.init()
    }

    public func voices(for provider: SpeechProvider) -> [SpeechVoice] {
        switch provider {
        case .kokoro: SpeechVoice.kokoro
        case .system: SpeechVoice.installed()
        }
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
        pendingSpeed?.cancel()
        if !parts.isEmpty {
            parts = []
            synthesizer.stopSpeaking(at: .immediate)
        }
        text = ""
        job?.cancel()
        job = nil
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
        rate = min(1.6, max(0.6, speed))
        switch provider {
        case .system:
            self.voice = voice.isEmpty ? nil : AVSpeechSynthesisVoice(identifier: voice)
            (self.text, position) = (text as NSString, 0)
            utter()
        case .kokoro:
            speaker = SpeechVoice.kokoro.first { $0.id == voice } ?? SpeechVoice.kokoro[0]
            self.quality = quality
            phrases = SpeechPhrases(text, language: String(speaker.phonemizer.prefix(2)))
            prefetch()
        }
    }

    private func finish(_ result: SpeechResult) {
        let callback = completion
        stop()
        callback?(result)
    }

    /// Stops if a device used in the last second disconnected. After a switch to another one, it's still there.
    /// macOS never keeps using a disconnected device, so the current one doesn't need a check.
    private func watchOutput() {
        Task { [weak self, session] in
            var recent = [AudioHardwareDevice]()
            while let self, self.session == session {
                let current = self.device()
                if recent.contains(where: { $0.id != current?.id && (try? $0.isAlive) != true }) { return self.finish(.completed) }
                recent = recent.suffix(9) + [current].compactMap { $0 }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    /// Changes the speed of the current reading, if there is one. Kokoro follows on its own.
    public func setSpeed(_ speed: Double) {
        rate = min(1.6, max(0.6, speed))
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

    private var utteranceRate: Float { AVSpeechUtteranceDefaultSpeechRate * Float(rate) }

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
        guard job == nil, !next.isFull else { return }
        guard var phrase = phrases.next() else {
            next.add(.finished(playing.isEmpty ? .empty : .completed))
            playNext()
            return
        }
        phrase.speed = rate
        job = worker.render(phrase.spokenText(for: speaker), voice: speaker, speed: rate, quality: quality) { [weak self, session, phrase] data in
            guard let self, self.session == session else { return }
            self.job = nil
            if let data, let audio = try? AVAudioPlayer(data: data) {
                audio.enableRate = true
                audio.prepareToPlay()
                self.next.add(.ready(audio, phrase))
            } else {
                self.next.add(.finished(.failed))
            }
            self.playNext()
        }
    }

    private func playNext() {
        switch next.take(speaking: due == nil, playing: !playing.isEmpty) {
        case nil: prefetch()
        case .finished(let result): finish(result)
        case .ready(let audio, let phrase): play(audio, phrase: phrase)
        }
    }

    private func play(_ audio: AVAudioPlayer, phrase: SpeechPhrase) {
        let timing = SpeechTiming(wav: audio.data ?? Data())
        let start = (due ?? 0) - timing.voice.lowerBound
        due = nil
        audio.delegate = self
        // A phrase that isn't ready in time starts as soon as it is.
        guard start > audio.deviceCurrentTime ? audio.play(atTime: start) : audio.play() else {
            finish(.failed)
            return
        }
        var cues: [(time: TimeInterval, range: NSRange?)] = phrase.onsets.map { (timing.time(at: $0.fraction), $0.range) }
        // Schedule the next phrase once this voice ends. Any earlier, and an interruption
        // that only pauses this phrase could make both speak at once.
        cues.append((timing.voice.upperBound, nil))
        playing.append((audio, Task { [weak self, cues] in
            for cue in cues {
                while !Task.isCancelled, audio.currentTime <= cue.time {
                    // The time stays at zero until scheduled audio starts. Another rate would move that start.
                    if audio.currentTime > 0, let rate = self?.rate { audio.rate = Float(rate / phrase.speed) }
                    let left = (cue.time - audio.currentTime) / Double(audio.rate)
                    // Wake up often enough to follow the speed slider.
                    try? await Task.sleep(for: .seconds(min(0.1, max(0.01, left))))
                }
                guard let self, !Task.isCancelled else { return }
                if let range = cue.range {
                    self.onRange?(range)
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

    nonisolated public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer,
                                             willSpeakRangeOfSpeechString range: NSRange,
                                             utterance current: AVSpeechUtterance) {
        Task { @MainActor in
            guard parts.first?.utterance === current, let words = parts[0].ranges.words(at: range),
                  !isChangingSpeed else { return }
            onRange?(NSRange(location: parts[0].start + words.location, length: words.length))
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
