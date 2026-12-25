import Accessibility
import Combine
import SwiftUI

enum UpdateResult: Equatable {
    case current, available(String), failed

    private struct Release: Decodable {
        let tag_name: String
        let draft: Bool
        let prerelease: Bool
    }

    // Both the bundle and the release tag use three unsigned decimal components.
    private static func version(_ text: String) -> [UInt]? {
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
        }
    }
}

@MainActor private final class UpdateChecker: ObservableObject {
    @Published private var task: Task<Void, Never>?
    @Published private(set) var result: UpdateResult?
    var checking: Bool { task != nil }

    func check(installed: String) {
        guard !checking else { return }
        result = nil
        task = Task {
            let outcome = await UpdateResult.check(installed: installed)
            guard !Task.isCancelled else { return }
            task = nil
            result = outcome
            AccessibilityNotification.Announcement(outcome.message).post()
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
    }
}

struct UpdateRow: View {
    static let installed = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
    private let project = URL(string: "https://github.com/marcoienibot/parry")!
    @StateObject private var checker = UpdateChecker()

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(L("version") + " " + Self.installed)
                    Link(L("sourceCode"), destination: project)
                }
                Text(checker.checking ? L("checkingUpdates") : checker.result?.message ?? L("updateHelp"))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let result = checker.result, result != .current {
                    Link(L("openReleases"), destination: project.appending(path: "releases/latest"))
                }
            }
            Spacer(minLength: 12)
            Button(L("checkUpdates")) { checker.check(installed: Self.installed) }
                .disabled(checker.checking)
        }
        .onDisappear { checker.cancel() }
    }
}
