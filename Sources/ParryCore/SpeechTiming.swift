import Foundation

/// Where the voice is in a rendered phrase, in seconds. The model adds silence
/// on both sides, more than a pause between two words or after a comma needs.
struct SpeechTiming {
    let duration: TimeInterval
    let voice: ClosedRange<TimeInterval>
    /// When the model started each word and how many sounds it has. Empty if that's unknown.
    let words: [(start: TimeInterval, sounds: Int)]

    /// The helper writes 16-bit mono samples at 24 kHz after a 44-byte header, then the words.
    init(wav: Data) {
        let size = wav.count < 44 ? 0 : wav.withUnsafeBytes { Int($0.loadUnaligned(fromByteOffset: 40, as: UInt32.self)) }
        let samples = wav.dropFirst(44).prefix(size)
        let (count, start, end) = samples.withUnsafeBytes { bytes in
            let samples = bytes.bindMemory(to: Int16.self)
            let isVoiced = { (sample: Int16) in sample.magnitude > 327 } // 1% of full scale
            // Audio without a voice plays in full.
            return (samples.count, samples.firstIndex(where: isVoiced) ?? 0,
                    samples.lastIndex(where: isVoiced).map { $0 + 1 } ?? samples.count)
        }
        duration = Double(count) / 24000
        voice = Double(start) / 24000 ... Double(end) / 24000
        let words = wav.dropFirst(44 + samples.count).withUnsafeBytes { bytes in
            stride(from: 0, to: bytes.count.isMultiple(of: 8) ? bytes.count : 0, by: 8).map { offset in
                (start: Double(bytes.loadUnaligned(fromByteOffset: offset, as: Int32.self)) / 24000,
                 sounds: Int(bytes.loadUnaligned(fromByteOffset: offset + 4, as: Int32.self)))
            }
        }
        let starts = [0] + words.map(\.start) + [duration]
        let isValid = zip(starts, starts.dropFirst()).allSatisfy { $0 <= $1 } && words.allSatisfy { $0.sounds >= 0 }
        self.words = isValid ? words : []
    }

    func time(at fraction: Double) -> TimeInterval {
        voice.lowerBound + fraction * (voice.upperBound - voice.lowerBound)
    }

    /// When to highlight words that start at these fractions of the text. eSpeak joins some words, such as
    /// “of the”, and splits others, such as “1912”, so match the words it spoke with the text by length.
    func times(at fractions: [Double], language: String) -> [TimeInterval] {
        var times = fractions.map(time(at:))
        // Mandarin has no spaces between spoken words. Rows of numbers have several spoken words
        // for each written one, too many to tell which is which.
        guard language != "zh-CN", !words.isEmpty, words.count <= 2 * fractions.count else { return times }
        let text = fractions + [1], end = voice.upperBound, starts = words.map { min($0.start, end) } + [end]
        let sounds = words.reduce(into: [0.0]) { $0.append($0.last! + Double($1.sounds + 1)) }
        let speech = sounds.map { $0 / sounds.last! }
        // The cheapest way to match the beginnings of both, and where its last pair of groups starts.
        // One side of a pair is always a single word.
        var best = Array(repeating: Array(repeating: (cost: Double.infinity, i: 0, j: 0), count: speech.count),
                         count: text.count)
        best[0][0].cost = 0
        for i in 1..<text.count {
            for j in 1..<speech.count {
                func match(_ from: Int, _ to: Int) {
                    let written = text[i] - text[from], spoken = speech[j] - speech[to]
                    let mismatch = (written - spoken) / (written + spoken)
                    let cost = best[from][to].cost + mismatch * mismatch + 0.1 * Double(i - from + j - to - 2)
                    if cost < best[i][j].cost { best[i][j] = (cost, from, to) }
                }
                for from in 0..<i { match(from, j - 1) }
                for to in 0..<j - 1 { match(i - 1, to) }
            }
        }
        var (i, j) = (text.count - 1, speech.count - 1)
        while i > 0 {
            let (_, from, to) = best[i][j]
            for word in from..<i {
                times[word] = starts[to] + (text[word] - text[from]) / (text[i] - text[from]) * (starts[j] - starts[to])
            }
            (i, j) = (from, to)
        }
        return times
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
