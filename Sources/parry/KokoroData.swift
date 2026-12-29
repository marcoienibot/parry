import Accessibility
import OSLog
import ParryCore
import SwiftUI

/// What Kokoro needs to read in one quality. It's only downloaded on request.
@MainActor final class KokoroData: ObservableObject {
    enum State { case idle, installing(Progress), failed(String) }
    @Published private(set) var state = State.idle
    private(set) var installation: Task<Void, Never>?
    var onInstall: (() -> Void)?
    let model: KokoroModel
    private let files: KokoroFiles
    private let quality: KokoroQuality

    init(files: KokoroFiles, quality: KokoroQuality) {
        self.files = files
        self.quality = quality
        model = .of(quality)
    }

    var isInstalled: Bool { files.isInstalled(quality) }

    func install(using install: @escaping (KokoroInstaller, (KokoroModel, URL) async throws -> Void) async throws -> Void = {
        try await $0.install(download: $1)
    }) {
        guard installation == nil else { return }
        let progress = Progress(totalUnitCount: model.size)
        progress.localizedDescription = L("installingKokoro")
        progress.localizedAdditionalDescription = ""
        state = .installing(progress)
        AccessibilityNotification.Announcement(L("installingKokoro")).post()
        installation = Task {
            do {
                try await install(KokoroInstaller(files: files, quality: quality)) {
                    try await $0.download(to: $1, progress: progress)
                }
                state = .idle
                AccessibilityNotification.Announcement("Kokoro · " + L("downloaded")).post()
            } catch where !Task.isCancelled {
                Logger().error("Kokoro installation failed: \(String(describing: error), privacy: .private)")
                // During its conversion, the full-precision model is there twice.
                let space = quality == .full ? model.size * 2 : model.size
                let failure = String(format: L("kokoroFailed"), space.formatted(.byteCount(style: .file)))
                state = .failed(failure)
                AccessibilityNotification.Announcement(failure).post()
            } catch { state = .idle }
            installation = nil
            if isInstalled { onInstall?() }
        }
    }

    func remove() { try? FileManager.default.removeItem(at: files.folder(for: quality)) }
}

/// Takes the place of the voice while Kokoro can't read yet.
struct KokoroDownload: View {
    @ObservedObject var data: KokoroData

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "arrow.down.circle.fill")
                .font(.title2).foregroundStyle(.tint).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(L("kokoroHelp")).fixedSize(horizontal: false, vertical: true)
                switch data.state {
                case .installing(let progress):
                    HStack {
                        ProgressView(progress)
                        Button(role: .cancel) { data.installation?.cancel() }
                    }
                case .failed(let failure):
                    Text(failure).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                    download
                case .idle: download
                }
            }
        }.padding(.vertical, 3)
    }

    private var download: some View {
        Button(String(format: L("download"), data.model.size.formatted(.byteCount(style: .file)))) { data.install() }
            .buttonStyle(.borderedProminent)
    }
}
