import AVFoundation
import Foundation

public enum SpeechResult: Sendable {
    case completed, empty, failed
}

/// Rendering later phrases may finish, or fail, before the current audio ends.
/// Hold each outcome, in order, until the playback delegate asks for it.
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

    mutating func take(playing: Bool) -> Outcome? {
        playing || outcomes.isEmpty ? nil : outcomes.removeFirst()
    }
}

@MainActor
public final class SpeechEngine: NSObject, AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate {
    private lazy var synthesizer: AVSpeechSynthesizer = {
        let synth = AVSpeechSynthesizer()
        synth.delegate = self
        return synth
    }()
    private var utterance: AVSpeechUtterance?
    private var ranges = SpeechRanges()
    private var onRange: ((NSRange) -> Void)?
    private var completion: ((SpeechResult) -> Void)?

    private let worker: SpeechWorker
    private var session = UUID()
    private var job: SpeechJob?
    private var phrases = SpeechPhrases()
    private var next = SpeechPrefetch<AVAudioPlayer>()
    private var player: AVAudioPlayer?
    private var highlight: Task<Void, Never>?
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

    /// Replacing or stopping a request invalidates all its pending callbacks.
    public func stop() {
        session = UUID()
        onRange = nil
        completion = nil
        if utterance != nil {
            utterance = nil
            synthesizer.stopSpeaking(at: .immediate)
        }
        job?.cancel()
        job = nil
        highlight?.cancel()
        highlight = nil
        player?.stop()
        player = nil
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
        rate = min(1.6, max(0.6, speed))
        switch provider {
        case .system:
            let voice = voice.isEmpty ? nil : AVSpeechSynthesisVoice(identifier: voice)
            ranges = SpeechRanges(text, voice: voice?.identifier ?? "", language: voice?.language ?? "")
            let utterance = AVSpeechUtterance(string: ranges.text)
            utterance.voice = voice
            utterance.rate = AVSpeechUtteranceDefaultSpeechRate * Float(rate)
            self.utterance = utterance
            synthesizer.speak(utterance)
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

    // Render one phrase at a time until two are ready to follow the current one.
    private func prefetch() {
        guard job == nil, !next.isFull else { return }
        guard let phrase = phrases.next() else {
            next.add(.finished(player == nil ? .empty : .completed))
            playNext()
            return
        }
        job = worker.render(phrase.spokenText(for: speaker), voice: speaker, speed: rate, quality: quality) { [weak self, session] data in
            guard let self, self.session == session else { return }
            self.job = nil
            if let data, let audio = try? AVAudioPlayer(data: data), audio.prepareToPlay() {
                self.next.add(.ready(audio, phrase))
            } else {
                self.next.add(.finished(.failed))
            }
            self.playNext()
        }
    }

    private func playNext() {
        switch next.take(playing: player != nil) {
        case nil: prefetch()
        case .finished(let result): finish(result)
        case .ready(let audio, let phrase): play(audio, phrase: phrase)
        }
    }

    private func play(_ audio: AVAudioPlayer, phrase: SpeechPhrase) {
        player = audio
        audio.delegate = self
        guard audio.play() else { finish(.failed); return }
        highlight = Task { [weak self] in
            for mark in phrase.onsets {
                let delay = audio.duration * mark.fraction - audio.currentTime
                if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
                guard !Task.isCancelled, self?.player === audio else { return }
                self?.onRange?(mark.range)
            }
        }
        prefetch()
    }

    nonisolated public func audioPlayerDidFinishPlaying(_ audio: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            guard player === audio else { return }
            highlight?.cancel()
            player = nil
            if flag { playNext() } else { finish(.failed) }
        }
    }

    nonisolated public func audioPlayerDecodeErrorDidOccur(_ audio: AVAudioPlayer, error: Error?) {
        Task { @MainActor in if player === audio { finish(.failed) } }
    }

    nonisolated public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer,
                                             willSpeakRangeOfSpeechString range: NSRange,
                                             utterance current: AVSpeechUtterance) {
        Task { @MainActor in if utterance === current, let words = ranges.words(at: range) { onRange?(words) } }
    }

    nonisolated public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish current: AVSpeechUtterance) {
        Task { @MainActor in if utterance === current { utterance = nil; finish(.completed) } }
    }

    nonisolated public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel current: AVSpeechUtterance) {
        Task { @MainActor in if utterance === current { utterance = nil; finish(.failed) } }
    }
}
