import Foundation
import Testing
@testable import parry

private let releases = "https://github.com/marcoienibot/parry/releases"

private func checkUpdate(tag: String = "v1.2.10", status: Int = 200, destination: String? = nil) async -> UpdateResult {
    await UpdateResult.check(installed: "1.2.9") { request in
        #expect(request.url?.absoluteString == releases + "/latest")
        #expect(request.httpMethod == "HEAD")
        #expect(request.httpBody == nil)
        #expect(request.timeoutInterval == 15)
        let url = try #require(URL(string: destination ?? releases + "/tag/" + tag))
        return (Data(), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}

@Test func updateCheckComparesNumericVersionsWithoutOfferingDowngrades() async {
    #expect(await checkUpdate() == .available("1.2.10"))
    #expect(await checkUpdate(tag: "v1.10.0") == .available("1.10.0"))
    #expect(await checkUpdate(tag: "v2.0.0") == .available("2.0.0"))
    #expect(await checkUpdate(tag: "v1.2.9") == .current)
    #expect(await checkUpdate(tag: "v1.2.8") == .current)
    #expect(await checkUpdate(tag: "v0.10.10") == .current)
}

@Test(arguments: ["", "1.2.10", "V1.2.10", "vv1.2.10", "v2", "v2.0", "v2.0.0.0", "v2..0", "v.2.0",
                  "v2.0.", "v2.-1.0", "v2.+1.0", "v2.01.0", "v2.0.0-beta", "v2.0.0\n", "v2.0.０",
                  "v2.0.18446744073709551616"])
func updateCheckRejectsMalformedTags(_ tag: String) async {
    #expect(await checkUpdate(tag: tag) == .failed)
}

@Test func updateCheckRequiresAPublishedReleaseAndValidResponse() async {
    let moved = "https://github.com/new-owner/Parry.mac/releases/tag/v1.2.10"
    #expect(await checkUpdate(destination: moved) == .available("1.2.10"))
    for destination in [releases, releases + "/latest", moved + "/more", moved + "?x", moved + "#x",
                        "http://github.com/marcoienibot/parry/releases/tag/v1.2.10",
                        "https://github.com.example.com/marcoienibot/parry/releases/tag/v1.2.10",
                        "https://github.com/other/parry/extra/releases/tag/v1.2.10",
                        "https://github.com/other/../releases/tag/v1.2.10"] {
        #expect(await checkUpdate(destination: destination) == .failed)
    }
    #expect(await checkUpdate(status: 403) == .failed)
    #expect(await checkUpdate(status: 404) == .failed)
    #expect(await checkUpdate(status: 503) == .failed)
    let offline = await UpdateResult.check(installed: "1.2.9") { _ in throw URLError(.notConnectedToInternet) }
    #expect(offline == .failed)
}

@Test func invalidInstalledVersionSkipsUpdateRequest() async {
    let result = await UpdateResult.check(installed: "v1.2.3") { _ in
        Issue.record("Unexpected request")
        throw URLError(.badURL)
    }
    #expect(result == .failed)
}

@Test func settingsSearchIncludesUpdatesAndSourceCode() {
    for key in ["version", "checkUpdates", "installUpdate", "sourceCode", "GitHub"] {
        #expect(Page.general.matches(L(key)))
    }
}

@Test func updateInstallerPinsTheReleaseAndChecksTheExactImage() throws {
    let app = URL(filePath: "/Applications/parry.app")
    for version in ["1.2.9", "1.2.8", "../1.2.10", "1.2.10?other", "2.0.0-beta"] {
        #expect(UpdateInstaller(version: version, installed: "1.2.9", app: app) == nil)
    }

    let installer = try #require(UpdateInstaller(version: "1.2.10", installed: "1.2.9", app: app))
    #expect(installer.imageURL.absoluteString ==
            "https://github.com/marcoienibot/parry/releases/download/v1.2.10/parry-1.2.10.dmg")
    let image = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: image) }
    try Data("abc".utf8).write(to: image)
    let digest = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
    let checksum = Data("\(digest)  parry-1.2.10.dmg\n".utf8)
    try installer.verify(image: image, checksum: checksum)
    #expect(throws: (any Error).self) {
        try installer.verify(image: image, checksum: Data("\(digest)  parry-1.2.9.dmg\n".utf8))
    }
    try Data("changed".utf8).write(to: image)
    #expect(throws: (any Error).self) { try installer.verify(image: image, checksum: checksum) }
}

private func makeUpdateApp(_ app: URL, version: String, id: String = "com.marcoienibot.parry",
                           files: [String] = ["MacOS/parry", "Helpers/parry-speech"]) throws {
    let contents = app.appending(path: "Contents")
    for path in files {
        let file = contents.appending(path: path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: URL(filePath: "/usr/bin/true"), to: file)
    }
    let info = ["CFBundleIdentifier": id, "CFBundleShortVersionString": version,
                "CFBundleExecutable": "parry", "CFBundlePackageType": "APPL"]
    try PropertyListEncoder().encode(info).write(to: contents.appending(path: "Info.plist"))
    let sign = Process()
    sign.executableURL = URL(filePath: "/usr/bin/codesign")
    sign.arguments = ["--force", "--sign", "-", app.path]
    try sign.run()
    sign.waitUntilExit()
    try #require(sign.terminationStatus == 0)
}

@Test func updateInstallerRequiresAWritableAppBeforeDownloading() async throws {
    let files = FileManager.default
    let app = files.temporaryDirectory.appending(path: UUID().uuidString + ".app")
    try makeUpdateApp(app, version: "1.0.0")
    defer {
        try? files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: app.path)
        try? files.removeItem(at: app)
    }
    let installer = try #require(UpdateInstaller(version: "2.0.0", installed: "1.0.0", app: app))
    try files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: app.path)
    #expect(!installer.canReplace)
    await #expect(throws: (any Error).self) {
        try await installer.install(download: { _, _ in
            Issue.record("Unexpected download")
            throw URLError(.badURL)
        }, relaunch: { _ in Issue.record("Unexpected relaunch") })
    }
}

@Test(arguments: [false, true])
func updateInstallerCleansUpAfterBadChecksumOrCancellation(cancel: Bool) async throws {
    let files = FileManager.default
    let app = files.temporaryDirectory.appending(path: UUID().uuidString + ".app")
    defer { try? files.removeItem(at: app) }
    try makeUpdateApp(app, version: "1.0.0")
    let installer = try #require(UpdateInstaller(version: "2.0.0", installed: "1.0.0", app: app))
    try await Task {
        var staging: URL?
        do {
            try await installer.install(download: { source, image in
                #expect(source == installer.imageURL)
                staging = image.deletingLastPathComponent()
                try Data("invalid".utf8).write(to: image)
                if cancel { withUnsafeCurrentTask { $0?.cancel() } }
                return Data()
            }, relaunch: { _ in Issue.record("Unexpected relaunch") })
            Issue.record("Unexpected installation")
        } catch {
            #expect((error is CancellationError) == cancel)
        }
        let directory = try #require(staging)
        #expect(!files.fileExists(atPath: directory.path))
        #expect(files.fileExists(atPath: app.path))
    }.value
}

@Test func updateInstallerRestoresThePreviousAppIfRelaunchFails() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let app = directory.appending(path: "Current.app")
    let staged = directory.appending(path: "parry.app")
    try makeUpdateApp(app, version: "1.0.0")
    try makeUpdateApp(staged, version: "2.0.0")
    let installer = try #require(UpdateInstaller(version: "2.0.0", installed: "1.0.0", app: app))
    #expect(installer.canReplace)
    let previous = try installer.validateInstalledApp()
    let info = app.appending(path: "Contents/Info.plist")
    let before = try Data(contentsOf: info)
    let after = try Data(contentsOf: staged.appending(path: "Contents/Info.plist"))
    enum Failure: Error { case launch }
    await #expect(throws: Failure.launch) {
        try await installer.replace(previous, with: staged) { url in
            #expect(url == app)
            #expect(try Data(contentsOf: info) == after)
            throw Failure.launch
        }
    }
    #expect(try Data(contentsOf: info) == before)
    try await installer.replace(previous, with: staged) { url in #expect(url == app) }
    #expect(try Data(contentsOf: info) == after)
}

@Test func updateInstallerKeepsConcurrentReplacementAndBackupIfRelaunchFails() async throws {
    let files = FileManager.default
    let directory = files.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? files.removeItem(at: directory) }
    let app = directory.appending(path: "Current.app")
    let staged = directory.appending(path: "parry.app")
    let other = directory.appending(path: "Other.app")
    try makeUpdateApp(app, version: "1.0.0")
    try makeUpdateApp(staged, version: "2.0.0")
    // Even another copy of the same version must be left alone.
    try makeUpdateApp(other, version: "2.0.0")
    let before = try Data(contentsOf: app.appending(path: "Contents/Info.plist"))
    let installer = try #require(UpdateInstaller(version: "2.0.0", installed: "1.0.0", app: app))
    let previous = try installer.validateInstalledApp()
    await #expect(throws: (any Error).self) {
        try await installer.replace(previous, with: staged) { url in
            try files.moveItem(at: url, to: directory.appending(path: "Moved.app"))
            try files.moveItem(at: other, to: url)
            throw CocoaError(.fileReadUnknown)
        }
    }
    #expect(!files.fileExists(atPath: other.path))
    #expect(try Data(contentsOf: staged.appending(path: "Contents/Info.plist")) == before)
    #expect(try Data(contentsOf: app.appending(path: "Contents/Info.plist")) != before)
}

@Test(arguments: [["MacOS/parry"], ["MacOS/parry", "Helpers/parry-speech"], ["MacOS/parry", "Resources/Kokoro/voices.bin"]])
func updateInstallerAcceptsVersionsWithoutKokoro(_ files: [String]) async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let app = directory.appending(path: "Current.app")
    let staged = directory.appending(path: "parry.app")
    try makeUpdateApp(app, version: "1.0.0")
    try makeUpdateApp(staged, version: "2.0.0", files: files)
    let installer = try #require(UpdateInstaller(version: "2.0.0", installed: "1.0.0", app: app))
    try await installer.replace(installer.validateInstalledApp(), with: staged) { _ in }
    // The version without Kokoro has to be able to update as well.
    let newer = directory.appending(path: "Newer.app")
    try makeUpdateApp(newer, version: "3.0.0")
    let next = try #require(UpdateInstaller(version: "3.0.0", installed: "2.0.0", app: app))
    try await next.replace(next.validateInstalledApp(), with: newer) { _ in }
}

@Test(arguments: ["identifier", "version", "signature", "helper", "changedInstallation", "sameVersionReplacement"])
func updateInstallerRejectsInvalidBundlesBeforeReplacingTheApp(_ problem: String) async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let app = directory.appending(path: "Current.app")
    let staged = directory.appending(path: "parry.app")
    try makeUpdateApp(app, version: "1.0.0")
    let installer = try #require(UpdateInstaller(version: "2.0.0", installed: "1.0.0", app: app))
    let previous = try installer.validateInstalledApp()
    try makeUpdateApp(staged, version: problem == "version" ? "1.5.0" : "2.0.0",
                      id: problem == "identifier" ? "other.app" : "com.marcoienibot.parry")
    if problem == "signature" {
        try Data("invalid".utf8).write(to: staged.appending(path: "Contents/_CodeSignature/CodeResources"))
    } else if problem == "helper" {
        try FileManager.default.setAttributes([.posixPermissions: 0o644],
            ofItemAtPath: staged.appending(path: "Contents/Helpers/parry-speech").path)
    } else if problem == "sameVersionReplacement" || problem == "changedInstallation" {
        try FileManager.default.moveItem(at: app, to: directory.appending(path: "Original.app"))
        try makeUpdateApp(app, version: problem == "sameVersionReplacement" ? "1.0.0" : "3.0.0")
    }
    let info = app.appending(path: "Contents/Info.plist")
    let before = try Data(contentsOf: info)
    await #expect(throws: (any Error).self) {
        try await installer.replace(previous, with: staged) { _ in Issue.record("Unexpected relaunch") }
    }
    #expect(try Data(contentsOf: info) == before)
}
