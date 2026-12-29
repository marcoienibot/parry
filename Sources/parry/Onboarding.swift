import Accessibility
import AppKit
import Combine
import SwiftUI

/// The introduction at the first launch. While it's open, its step is saved, because macOS can ask to
/// reopen parry for a new permission.
@MainActor final class Onboarding: ObservableObject {
    enum Step: Int, CaseIterable {
        case voice = 1, access, practice

        var previous: Self? { Self(rawValue: rawValue - 1) }
        var next: Self? { Self(rawValue: rawValue + 1) }
        var title: String { self == .voice ? "chooseVoice" : self == .access ? "allowReading" : "tryIt" }
        /// Such as "Step 1 of 3. Choose a voice"
        func spokenTitle(localize: (String) -> String = L) -> String {
            String(format: localize("step"), rawValue.formatted(), Self.allCases.count.formatted()) + ". " + localize(title)
        }
    }

    private static let key = "onboarding"
    private let reader: Reader
    private let store: UserDefaults
    private var readings = Set<AnyCancellable>()
    @Published var step = Step.voice {
        didSet {
            store.set(step.rawValue, forKey: Self.key)
            guard oldValue != step else { return }
            reader.settingsPageChanged()
            worked = false
        }
    }
    /// The latest reading in the last step was heard.
    @Published private(set) var worked = false

    /// Where to start at launch, or nil for someone who closed the introduction or knows an older version.
    static func pending(in store: UserDefaults) -> Step? {
        if let step = store.object(forKey: key) as? Int { return Step(rawValue: step) ?? .voice }
        return store.bool(forKey: "introduced") ? nil : .voice
    }

    init(reader: Reader, store: UserDefaults) {
        self.reader = reader
        self.store = store
        // A new reading is a new try, but a pause isn't. A message says that it failed.
        reader.$active.map { $0 != nil }.removeDuplicates().sink { [weak self] in if $0 { self?.worked = false } }.store(in: &readings)
        reader.$feedback.sink { [weak self] in if $0 != nil { self?.worked = false } }.store(in: &readings)
        reader.$previewRange.sink { [weak self] word in
            if word != nil, self?.step == .practice { self?.worked = true }
        }.store(in: &readings)
    }

    func finish() {
        store.set(true, forKey: "introduced")
        store.removeObject(forKey: Self.key)
    }
}

final class OnboardingWindow: NSWindow {
    let progress: Onboarding
    var isQuitting = false
    private var steps: AnyCancellable?

    init(_ progress: Onboarding, navigation: Navigation, reader: Reader) {
        self.progress = progress
        let size = NSSize(width: 580, height: 550)
        super.init(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .resizable],
                   backing: .buffered, defer: true)
        title = "parry"
        isReleasedWhenClosed = false
        collectionBehavior.insert(.moveToActiveSpace)
        contentViewController = NSHostingController(
            rootView: OnboardingView(progress: progress, reader: reader, navigation: navigation) { [weak self] in self?.close() })
        setContentSize(size)
        center()
        // VoiceOver reads the title when the window opens or comes forward.
        steps = progress.$step.sink { [weak self] in self?.setAccessibilityTitle($0.spokenTitle()) }
    }

    /// Ends the introduction at any step. AppKit also closes the window while quitting, but then it continues next time.
    override func close() {
        if !isQuitting { progress.finish() }
        super.close()
    }
}

struct OnboardingView: View {
    @ObservedObject var progress: Onboarding
    @ObservedObject var reader: Reader
    @ObservedObject var navigation: Navigation
    let close: () -> Void
    @AccessibilityFocusState private var heading: Bool

    var body: some View {
        VStack(spacing: 0) {
            Form {
                switch progress.step {
                case .voice: voice
                case .access: access
                case .practice: practice
                }
            }
            .formStyle(.grouped)
            .id(progress.step)
            Divider()
            HStack {
                if let previous = progress.step.previous {
                    Button(L("back")) { progress.step = previous }.keyboardShortcut("[")
                }
                Spacer()
                forward
            }
            .controlSize(.large).padding(16)
            .overlay { steps }
        }
        .frame(minWidth: 500, minHeight: 420)
        .onChange(of: progress.step) { heading = true }
    }

    private var steps: some View {
        HStack(spacing: 8) {
            ForEach(Onboarding.Step.allCases, id: \.self) { step in
                Circle().fill(step == progress.step ? Color.accentColor : .secondary.opacity(0.4)).frame(width: 7, height: 7)
            }
        }.accessibilityHidden(true)
    }

    @ViewBuilder private var forward: some View {
        if progress.step == .access, !reader.allowed(.access) {
            Button(L("skip")) { progress.step = .practice }
        } else {
            Button(L(progress.step.next == nil ? "done" : "continue")) {
                if let next = progress.step.next { progress.step = next } else { close() }
            }
            .keyboardShortcut(.defaultAction)
        }
    }

    private func header(_ detail: String) -> some View {
        Section {
            Masthead(title: L(progress.step.title), detail: L(detail))
                .accessibilityElement()
                .accessibilityLabel(progress.step.spokenTitle() + ". " + L(detail))
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused($heading)
        }
    }

    @ViewBuilder private var voice: some View {
        header("chooseVoiceHelp")
        Section { VoiceChoice(reader: reader, choosing: $navigation.choosingVoice) }
        Section { SampleRow(reader: reader) }
    }

    @ViewBuilder private var access: some View {
        header("allowReadingHelp")
        Section {
            PermissionRow(reader: reader, permission: .access, isStep: true)
                // System Settings is in front while the person allows it there.
                .task {
                    while !Task.isCancelled {
                        reader.refreshPermissions()
                        try? await Task.sleep(for: .seconds(1))
                    }
                }
                .onChange(of: reader.allowed(.access)) { _, allowed in
                    if allowed { AccessibilityNotification.Announcement(L("allowed")).post() }
                }
        }
        Section { PermissionRow(reader: reader, permission: .screen) }
    }

    @ViewBuilder private var practice: some View {
        header("guide")
        Section {
            ShortcutRow(reader: reader)
            VStack(spacing: 8) {
                SampleView(reader: reader)
                if progress.worked {
                    Label(L("itWorks"), systemImage: "checkmark.circle.fill").font(.headline).foregroundStyle(.green)
                } else {
                    // The voice can take a moment to start the first time.
                    Text(reader.feedback ?? (reader.active == nil ? " " : L("reading"))).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 6)
            // Once parry is quiet, so VoiceOver doesn't talk over it
            .onChange(of: reader.active) { _, active in
                if active == nil, progress.worked { AccessibilityNotification.Announcement(L("itWorks")).post() }
            }
        }
        Section { HoverToggle(reader: reader) }
        Section {
            HStack(spacing: 10) {
                if let parrot = AppDelegate.parrot { Image(nsImage: parrot).accessibilityHidden(true) }
                Text(L("menuBar")).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
