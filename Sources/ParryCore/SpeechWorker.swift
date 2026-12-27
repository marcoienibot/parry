import Foundation

/// A single background queue owns both pipes. Each request yields one in-memory WAV.
/// Closing the filter on idle returns the whole model and ONNX allocator to macOS.
final class SpeechWorker {
    private let queue = DispatchQueue(label: "parry.kokoro", qos: .userInitiated)
    private let contents: URL
    private let idle: TimeInterval
    private var filter: SpeechFilter?
    private var release: DispatchWorkItem?

    init(contents: URL, idle: TimeInterval = 20) {
        self.contents = contents
        self.idle = idle
    }

    /// Start loading the model before there is a phrase to render.
    func prepare(quality: KokoroQuality) {
        queue.async { [self] in
            start(quality)
            releaseWhenIdle()
        }
    }

    /// Unload the model unless it has this quality.
    func unload(unless quality: KokoroQuality?) {
        queue.async { [self] in
            if filter?.quality != quality { filter = nil }
        }
    }

    func render(_ text: String, voice: SpeechVoice, speed: Double, quality: KokoroQuality,
                completion: @escaping @MainActor (Data?) -> Void) -> SpeechJob {
        let job = SpeechJob()
        queue.async { [self] in
            guard !job.isCancelled else { return }
            var data: Data?
            // The helper can die, even while idle. Give a failed phrase one more try with a fresh one.
            for _ in 0..<2 where data == nil && !job.isCancelled {
                start(quality)
                data = job.render(filter, text: text, voice: voice, speed: speed)
                if data == nil { filter = nil }
            }
            releaseWhenIdle()
            DispatchQueue.main.async { if !job.isCancelled { completion(data) } }
        }
        return job
    }

    private func start(_ quality: KokoroQuality) {
        if let filter, filter.quality == quality, filter.isRunning { return }
        // Each helper loads one model for its lifetime.
        filter = nil
        filter = try? SpeechFilter(contents: contents, quality: quality)
    }

    private func releaseWhenIdle() {
        release?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.filter = nil }
        release = item
        queue.asyncAfter(deadline: .now() + idle, execute: item)
    }
}

/// A running native inference cannot be interrupted inside a phrase. Terminate
/// a busy helper on cancellation so a replacement request doesn't queue behind it.
/// An already completed job leaves its warm model alone.
final class SpeechJob {
    private let lock = NSLock()
    private var cancelled = false
    private var active: SpeechFilter?

    var isCancelled: Bool { lock.withLock { cancelled } }

    func cancel() {
        lock.withLock {
            cancelled = true
            active?.terminate()
        }
    }

    func render(_ filter: SpeechFilter?, text: String, voice: SpeechVoice, speed: Double) -> Data? {
        guard let filter else { return nil }
        let start = lock.withLock {
            if cancelled { return false }
            active = filter
            return true
        }
        guard start else { return nil }
        let data = try? filter.render(text, voice: voice, speed: speed)
        return lock.withLock {
            active = nil
            return cancelled ? nil : data
        }
    }
}

final class SpeechFilter {
    let quality: KokoroQuality
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()

    init(contents: URL, quality: KokoroQuality = .full) throws {
        self.quality = quality
        process.executableURL = contents.appendingPathComponent("Helpers/parry-speech")
        process.arguments = quality == .compact ? ["--compact"] : []
        process.currentDirectoryURL = contents.appendingPathComponent("Resources/Kokoro")
        process.standardInput = input
        process.standardOutput = output
        // Native phonemizer diagnostics can include the text being read.
        process.standardError = FileHandle.nullDevice
        // An early helper exit should report failure, never signal the menu bar app.
        guard fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else {
            throw CocoaError(.fileWriteUnknown)
        }
        try process.run()
    }

    deinit {
        try? input.fileHandleForWriting.close()
        terminate()
    }

    var isRunning: Bool { process.isRunning }

    func terminate() {
        if isRunning { process.terminate() }
    }

    func render(_ text: String, voice: SpeechVoice, speed: Double) throws -> Data {
        let body = Data(text.replacingOccurrences(of: "\0", with: " ").utf8)
        guard isRunning, (1...4096).contains(body.count) else { throw CocoaError(.fileWriteUnknown) }
        let rate = Int((min(1.6, max(0.6, speed)) * 100).rounded())
        let header = "\(voice.id) \(rate) \(voice.phonemizer) \(body.count)\n"
        try input.fileHandleForWriting.write(contentsOf: Data(header.utf8) + body)
        let size = try readExactly(4).withUnsafeBytes { Int($0.loadUnaligned(as: UInt32.self)) }
        guard (44...4_348_844).contains(size) else { throw CocoaError(.fileReadCorruptFile) }
        return try readExactly(size)
    }

    private func readExactly(_ count: Int) throws -> Data {
        var data = Data()
        data.reserveCapacity(count)
        while data.count < count {
            guard let part = try output.fileHandleForReading.read(upToCount: count - data.count), !part.isEmpty else {
                throw CocoaError(.fileReadCorruptFile)
            }
            data.append(part)
        }
        return data
    }
}
