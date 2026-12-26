import Foundation

/// Where the voice is in a rendered phrase, in seconds. The model adds silence
/// on both sides, more than a pause between two words or after a comma needs.
struct SpeechTiming {
    let duration: TimeInterval
    let voice: ClosedRange<TimeInterval>

    /// The helper writes 16-bit mono samples at 24 kHz after a 44-byte header.
    init(wav: Data) {
        let (count, start, end) = wav.dropFirst(44).withUnsafeBytes { bytes in
            let samples = bytes.bindMemory(to: Int16.self)
            let isVoiced = { (sample: Int16) in sample.magnitude > 327 } // 1% of full scale
            // Audio without a voice plays in full.
            return (samples.count, samples.firstIndex(where: isVoiced) ?? 0,
                    samples.lastIndex(where: isVoiced).map { $0 + 1 } ?? samples.count)
        }
        duration = Double(count) / 24000
        voice = Double(start) / 24000 ... Double(end) / 24000
    }

    func time(at fraction: Double) -> TimeInterval {
        voice.lowerBound + fraction * (voice.upperBound - voice.lowerBound)
    }

    /// The silence to leave before the next voice, if this audio plays at `rate`.
    func pause(at end: SpeechBreak, speed: Double, rate: Double = 1) -> TimeInterval {
        switch end {
        // A soft ending, as in “south”, fades out under the next word.
        case .word: max(0.06, 0.08 / speed)
        case .clause: 0.2 / speed
        // The model's own silence already follows the speed.
        case .sentence: (duration - voice.upperBound) / rate + 0.3
        }
    }
}
