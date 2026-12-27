import Accessibility
import Combine
import OSLog
import SwiftUI

enum UpdateResult: Equatable {
    case current, available(String), failed, installFailed

    private struct Release: Decodable {
        let tag_name: String
        let draft: Bool
        let prerelease: Bool
    }

    // Both the bundle and the release tag use three unsigned decimal components.
    static func version(_ text: String) -> [UInt]? {
        var numbers: [UInt] = []
        for part in text.split(separator: ".", omittingEmptySubsequences: false) {
            guard let number = UInt(part), String(number) == part else { return nil }
            numbers.append(number)
        }
        return numbers.count == 3 ? numbers : nil
    }

    static func check(installed: String,
                      fetch: (URLRequest) async throws -> (Data, URLResponse) = fetchRelease) async -> Self {
        guard let current = version(installed) else { return .failed }
        let url = URL(string: "https://api.github.com/repos/marcoienibot/parry/releases/latest")!
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("parry", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await fetch(request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let release = try? JSONDecoder().decode(Release.self, from: data),
              !release.draft, !release.prerelease, release.tag_name.first == "v" else { return .failed }
        let name = String(release.tag_name.dropFirst())
        guard let latest = version(name) else { return .failed }
        return current.lexicographicallyPrecedes(latest) ? .available(name) : .current
    }

    private static func fetchRelease(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        return try await session.data(for: request)
    }

    var message: String {
        switch self {
        case .current: L("upToDate")
        case .available(let version): String(format: L("updateAvailable"), version)
        case .failed: L("updateFailed")
        case .installFailed: L("installFailed")
        }
    }
}

@MainActor final class UpdateChecker: ObservableObject {
    @Published private var checkTask: Task<Void, Never>?
    @Published private(set) var installation: Task<Void, Never>?
    @Published private(set) var result: UpdateResult?
    private(set) var installer: UpdateInstaller?
    var checking: Bool { checkTask != nil }
    var installing: Bool { installation != nil }

    func check(installed: String) {
        guard !checking, !installing else { return }
        installer = nil
        result = nil
        checkTask = Task {
            let outcome = await UpdateResult.check(installed: installed)
            guard !Task.isCancelled else { return }
            checkTask = nil
            if case .available(let version) = outcome,
               let update = UpdateInstaller(version: version, installed: installed, app: Bundle.main.bundleURL),
               update.canReplace {
                installer = update
            }
            result = outcome
            AccessibilityNotification.Announcement(outcome.message).post()
        }
    }

    func install(reader: Reader) {
        guard !installing, let installer else { return }
        AccessibilityNotification.Announcement(L("installingUpdate")).post()
        installation = Task {
            do {
                try await installer.install(relaunch: reader.relaunch)
                installation = nil
                guard !Task.isCancelled else { return }
                // A sheet opened during the download must not keep the old copy running.
                for window in NSApp.windows { window.preventsApplicationTerminationWhenModal = false }
                NSApp.terminate(nil)
            } catch {
                installation = nil
                guard !Task.isCancelled else { return }
                Logger().error("Update installation failed: \(String(describing: error), privacy: .private)")
                self.installer = nil
                result = .installFailed
                AccessibilityNotification.Announcement(UpdateResult.installFailed.message).post()
            }
        }
    }

    func cancelCheck() {
        guard !installing else { return }
        checkTask?.cancel()
        checkTask = nil
        installer = nil
        result = nil
    }
}

struct UpdateRow: View {
    static let installed = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
    private let project = URL(string: "https://github.com/marcoienibot/parry")!
    @ObservedObject var checker: UpdateChecker
    let reader: Reader

    private var status: String {
        if checker.installing { return L("installingUpdate") }
        if checker.checking { return L("checkingUpdates") }
        return checker.result?.message ?? L("updateHelp")
    }

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(L("version") + " " + Self.installed)
                    Link(L("sourceCode"), destination: project)
                }
                Text(status)
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let result = checker.result, result != .current {
                    Link(L("openReleases"), destination: project.appending(path: "releases/latest"))
                }
            }
            Spacer(minLength: 12)
            if checker.installer != nil {
                if checker.installing { ProgressView().controlSize(.small).accessibilityHidden(true) }
                Button(L("installUpdate")) { checker.install(reader: reader) }
                    .disabled(checker.installing)
            } else {
                Button(L("checkUpdates")) { checker.check(installed: Self.installed) }
                    .disabled(checker.checking)
            }
        }
        .onDisappear { checker.cancelCheck() }
    }
}
