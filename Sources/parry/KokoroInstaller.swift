import Foundation
import ParryCore

/// What the app doesn't contain: the voices and the model in one precision.
struct KokoroModel {
    struct Download {
        let path: String
        let checksum: String
        /// Rounded to megabytes
        let size: Int64

        var name: String { url.lastPathComponent }
        /// The path names a commit, so upstream can't replace the file like an asset of a GitHub release.
        var url: URL { URL(string: "https://huggingface.co/csukuangfj/\(path)")! }
    }

    let downloads: [Download]
    var size: Int64 { downloads.map(\.size).reduce(0, +) }

    static func of(_ quality: KokoroQuality) -> Self {
        let voices = Download(path: "kokoro-multi-lang-v1_0/resolve/f7b96bb6bef5c5da4d3aa4f4e0498fbbf62dc78b/voices.bin",
                              checksum: "1c5a5b983d3d50d8586d437a51f3faa2da7919ce76a013c081e65671a3447c29", size: 28_000_000)
        let model = switch quality {
        case .full:
            Download(path: "kokoro-multi-lang-v1_0/resolve/f7b96bb6bef5c5da4d3aa4f4e0498fbbf62dc78b/model.onnx",
                     checksum: "b40f62b166ac8164b0627ef48a0b358eda0985e272fb03ef5252e7206305da11", size: 326_000_000)
        case .compact:
            Download(path: "kokoro-int8-multi-lang-v1_0/resolve/57adb37fc0e8d4bd430cfc1b8f8c2294945b9af2/model.int8.onnx",
                     checksum: "75635ea3b85a32d00094dcdd61a258aba87c160f7c264c304a7b3ae9d734195e", size: 114_000_000)
        }
        return Self(downloads: [voices, model])
    }

    func download(to folder: URL, progress: Progress? = nil) async throws {
        for file in downloads {
            let part = progress.map { Progress(totalUnitCount: 1, parent: $0, pendingUnitCount: file.size) }
            try await UpdateInstaller.download(file.url, to: folder.appending(path: file.name), progress: part)
        }
    }
}

struct KokoroInstaller {
    let files: KokoroFiles
    let quality: KokoroQuality
    let model: KokoroModel

    init(files: KokoroFiles, quality: KokoroQuality, model: KokoroModel? = nil) {
        self.files = files
        self.quality = quality
        self.model = model ?? .of(quality)
    }

    /// The files appear together when they're complete.
    func install(download: (KokoroModel, URL) async throws -> Void) async throws {
        guard !files.isInstalled(quality) else { return }
        let disk = FileManager.default, folder = files.folder(for: quality)
        try disk.createDirectory(at: files.data, withIntermediateDirectories: true)
        // On the same volume. After a crash, macOS cleans it up.
        let staging = try disk.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                   appropriateFor: files.data, create: true)
        defer { try? disk.removeItem(at: staging) }

        let staged = staging.appending(path: folder.lastPathComponent)
        try disk.createDirectory(at: staged, withIntermediateDirectories: false)
        try await download(model, staged)
        for file in model.downloads where try UpdateInstaller.digest(of: staged.appending(path: file.name)) != file.checksum {
            throw CocoaError(.fileReadCorruptFile)
        }
        if quality == .full { try await convert(in: staged) }
        try Task.checkCancellation()
        // Only an incomplete folder can be in the way.
        try? disk.removeItem(at: folder)
        try disk.moveItem(at: staged, to: folder)
    }

    /// ONNX Runtime can only map models in its own format, so let the helper load the original and save it.
    private func convert(in folder: URL) async throws {
        let disk = FileManager.default, model = folder.appending(path: "model.ort")
        let resources = folder.deletingLastPathComponent().appending(path: "resources")
        try disk.copyItem(at: files.resources, to: resources)
        try disk.moveItem(at: folder.appending(path: "model.onnx"), to: model)
        try Data("""
            SessionConfig.session.load_model_format=ONNX
            SessionConfig.session.save_model_format=ORT
            SessionConfig.session.optimized_model_filepath=mapped.ort

            """.utf8).write(to: resources.appending(path: "model.cfg"))

        let helper = Process()
        helper.executableURL = files.helper
        helper.arguments = [folder.path]
        helper.currentDirectoryURL = resources
        helper.standardInput = FileHandle.nullDevice
        // Process.waitUntilExit only returns on the thread that started the helper, and an await can change it.
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { exit in
                helper.terminationHandler = { _ in exit.resume() }
                do {
                    try helper.run()
                    // onCancel can't stop a helper that hasn't started.
                    if Task.isCancelled { helper.terminate() }
                } catch { exit.resume(throwing: error) }
            }
        } onCancel: {
            if helper.isRunning { helper.terminate() }
        }
        guard helper.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
        try disk.removeItem(at: model)
        try disk.moveItem(at: resources.appending(path: "mapped.ort"), to: model)
    }
}
