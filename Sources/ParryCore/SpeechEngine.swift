import AVFoundation
import Foundation

@MainActor
public final class SpeechEngine: NSObject, AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate {
    private lazy var synthesizer: AVSpeechSynthesizer = {
        let synth = AVSpeechSynthesizer()
        synth.delegate = self
        return synth
    }()
    private var utterance: AVSpeechUtterance?
    private var onRange: ((NSRange) -> Void)?
    private var completion: ((Bool) -> Void)?

    private let worker = SpeechWorker()
    private var session = UUID()
    private var job: SpeechJob?
    private var phrases = SpeechPhrases()
    private var next: (AVAudioPlayer, SpeechPhrase)?
    private var player: AVAudioPlayer?
    private var highlight: Task<Void, Never>?
    private var speaker = SpeechVoice.kokoro[0]
    private var rate = 1.0

    public override init() { super.init() }

    public func voices(for provider: SpeechProvider) -> [SpeechVoice] {
        switch provider {
        case .kokoro: SpeechVoice.kokoro
        case .system: SpeechVoice.installed()
        }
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
        next = nil
        phrases = SpeechPhrases()
    }

    public func speak(_ text: String, provider: SpeechProvider, voice: String, speed: Double,
                      onRange: @escaping (NSRange) -> Void, completion: @escaping (Bool) -> Void) {
        stop()
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            completion(false)
            return
        }
        self.onRange = onRange
        self.completion = completion
        rate = min(1.6, max(0.6, speed))
        switch provider {
        case .system:
            let utterance = AVSpeechUtterance(string: text)
            if !voice.isEmpty { utterance.voice = AVSpeechSynthesisVoice(identifier: voice) }
            utterance.rate = AVSpeechUtteranceDefaultSpeechRate * Float(rate)
            self.utterance = utterance
            synthesizer.speak(utterance)
        case .kokoro:
            speaker = SpeechVoice.kokoro.first { $0.id == voice } ?? SpeechVoice.kokoro[0]
            phrases = SpeechPhrases(text)
            prefetch()
        }
    }

    private func finish(_ success: Bool) {
        let callback = completion
        stop()
        callback?(success)
    }

    // Prepare at most one phrase ahead while the current one plays.
    private func prefetch() {
        guard let phrase = phrases.next() else {
            if player == nil { finish(false) }
            return
        }
        job = worker.render(phrase.text, voice: speaker, speed: rate) { [weak self, session] data in
            guard let self, self.session == session else { return }
            self.job = nil
            guard let data, let player = try? AVAudioPlayer(data: data), player.prepareToPlay() else {
                self.finish(false)
                return
            }
            self.next = (player, phrase)
            if self.player == nil { self.playNext() }
        }
    }

    private func playNext() {
        guard let (audio, phrase) = next else {
            if job == nil { finish(true) }
            return
        }
        next = nil
        player = audio
        audio.delegate = self
        guard audio.play() else { finish(false); return }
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
            if flag { playNext() } else { finish(false) }
        }
    }

    nonisolated public func audioPlayerDecodeErrorDidOccur(_ audio: AVAudioPlayer, error: Error?) {
        Task { @MainActor in if player === audio { finish(false) } }
    }

    nonisolated public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer,
                                             willSpeakRangeOfSpeechString range: NSRange,
                                             utterance current: AVSpeechUtterance) {
        Task { @MainActor in if utterance === current { onRange?(range) } }
    }

    nonisolated public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish current: AVSpeechUtterance) {
        Task { @MainActor in if utterance === current { utterance = nil; finish(true) } }
    }

    nonisolated public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel current: AVSpeechUtterance) {
        Task { @MainActor in if utterance === current { utterance = nil; finish(false) } }
    }
}
