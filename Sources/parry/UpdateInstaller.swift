import CryptoKit
import Foundation

struct UpdateInstaller {
    private enum Failure: Error { case invalidDownload, invalidApp, commandFailed, rollbackFailed }

    let version: String
    let installed: String
    let app: URL

    var imageURL: URL {
        URL(string: "https://github.com/marcoienibot/parry/releases/download/v\(version)/parry-\(version).dmg")!
    }

    var canReplace: Bool {
        FileManager.default.isWritableFile(atPath: app.path) &&
            FileManager.default.isWritableFile(atPath: app.deletingLastPathComponent().path) &&
            (try? app.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly == false
    }

    init?(version: String, installed: String, app: URL) {
        guard let current = UpdateResult.version(installed), let latest = UpdateResult.version(version),
              current.lexicographicallyPrecedes(latest), app.pathExtension == "app" else { return nil }
        self.version = version
        self.installed = installed
        self.app = app
    }

    func validateInstalledApp() throws -> (dev_t, ino_t) {
        guard canReplace else { throw Failure.invalidApp }
        return try validate(app, version: installed)
    }

    func install(download: (URL, URL) async throws -> Data = downloadImage,
                 relaunch: @MainActor (URL) async throws -> Void) async throws {
        try Task.checkCancellation()
        let previous = try validateInstalledApp()
        let files = FileManager.default
        let staging = try files.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                    appropriateFor: app, create: true)
        let disk = staging.appending(path: "disk")
        let image = staging.appending(path: imageURL.lastPathComponent)
        let staged = staging.appending(path: "parry.app")
        var keepBackup = false
        defer {
            try? files.removeItem(at: image)
            if !keepBackup { try? files.removeItem(at: staged) }
            // Only remove an empty directory. Never recurse into a failed mount.
            rmdir(staging.path)
        }
        let checksum = try await download(imageURL, image)
        try Task.checkCancellation()
        try verify(image: image, checksum: checksum)

        try Task.checkCancellation()
        try run("/usr/bin/hdiutil", ["attach", "-quiet", "-readonly", "-nobrowse", "-noautoopen",
                                     "-mountpoint", disk.path, image.path])
        let copy = Result {
            try Task.checkCancellation()
            try files.copyItem(at: disk.appending(path: "parry.app"), to: staged)
        }
        do {
            try run("/usr/bin/hdiutil", ["detach", "-quiet", disk.path])
        } catch {
            try run("/usr/bin/hdiutil", ["detach", "-quiet", "-force", disk.path])
        }
        try copy.get()
        do {
            try await replace(previous, with: staged, relaunch: relaunch)
        } catch Failure.rollbackFailed {
            keepBackup = true
            throw Failure.rollbackFailed
        }
    }

    private static func downloadImage(from source: URL, to image: URL) async throws -> Data {
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (checksum, metadata) = try await session.data(from: source.appendingPathExtension("sha256"))
        guard (metadata as? HTTPURLResponse)?.statusCode == 200 else { throw Failure.invalidDownload }
        try await Self.download(source, to: image)
        return checksum
    }

    static func download(_ source: URL, to file: URL, progress: Progress? = nil) async throws {
        final class Observer: NSObject, URLSessionTaskDelegate {
            let progress: Progress
            init(_ progress: Progress) { self.progress = progress }
            func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
                progress.addChild(task.progress, withPendingUnitCount: progress.totalUnitCount)
            }
        }
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (download, response) = try await session.download(from: source, delegate: progress.map(Observer.init))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure.invalidDownload }
        try FileManager.default.moveItem(at: download, to: file)
    }

    static func digest(of file: URL) throws -> String {
        let data = try Data(contentsOf: file, options: .alwaysMapped)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    func verify(image: URL, checksum: Data) throws {
        let digest = try Self.digest(of: image)
        // Match the exact shasum output produced by package-dmg.sh.
        guard checksum == Data("\(digest)  \(imageURL.lastPathComponent)\n".utf8) else {
            throw Failure.invalidDownload
        }
    }

    func replace(_ previous: (dev_t, ino_t), with staged: URL,
                 relaunch: @MainActor (URL) async throws -> Void) async throws {
        try Task.checkCancellation()
        let replacement = try validate(staged, version: version)
        try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", staged.path])
        // Even a different copy of the same version could have taken its place during the download.
        guard try validateInstalledApp() == previous else { throw Failure.invalidApp }

        // Keep the old bundle on the same volume until macOS accepts the new one.
        func swap() throws {
            guard renamex_np(app.path, staged.path, UInt32(RENAME_SWAP)) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
        try Task.checkCancellation()
        try swap()
        do {
            try await relaunch(app)
        } catch {
            // Another installer may have replaced the app while macOS was launching it.
            do {
                guard try identity(app) == replacement, try identity(staged) == previous else {
                    throw Failure.rollbackFailed
                }
                try swap()
            } catch { throw Failure.rollbackFailed }
            throw error
        }
    }

    private func identity(_ bundle: URL) throws -> (dev_t, ino_t) {
        var info = stat()
        guard lstat(bundle.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { throw Failure.invalidApp }
        return (info.st_dev, info.st_ino)
    }

    private func validate(_ bundle: URL, version: String) throws -> (dev_t, ino_t) {
        let id = try identity(bundle)
        let contents = bundle.appending(path: "Contents")
        let data = try Data(contentsOf: contents.appending(path: "Info.plist"))
        guard let info = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              info["CFBundleIdentifier"] as? String == "com.marcoienibot.parry",
              info["CFBundleShortVersionString"] as? String == version,
              info["CFBundleExecutable"] as? String == "parry" else { throw Failure.invalidApp }
        for path in ["MacOS/parry", "Helpers/parry-speech"] {
            let tool = contents.appending(path: path)
            // A later version may not include the helper that runs Kokoro.
            if path != "MacOS/parry", !FileManager.default.fileExists(atPath: tool.path) { continue }
            guard try tool.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true,
                  FileManager.default.isExecutableFile(atPath: tool.path) else { throw Failure.invalidApp }
        }
        return id
    }

    private func run(_ executable: String, _ arguments: [String]) throws {
        let task = Process()
        task.executableURL = URL(filePath: executable)
        task.arguments = arguments
        task.standardInput = FileHandle.nullDevice
        try task.run()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { throw Failure.commandFailed }
    }
}
