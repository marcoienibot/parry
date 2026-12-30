import Accessibility
import AppKit
import SwiftUI
import ParryCore

private let parrotImage = Bundle.main.url(forResource: "Parrot", withExtension: "svg")
    .flatMap(NSImage.init(contentsOf:)) ?? NSImage()

enum Page: String, CaseIterable {
    case general, reading = "readingPage", permissions
    var symbol: String {
        switch self {
        case .general: "gearshape.fill"
        case .reading: "waveform"
        case .permissions: "hand.raised.fill"
        }
    }
    var color: Color {
        switch self {
        case .general: .gray
        case .reading: .teal
        case .permissions: .blue
        }
    }
    var terms: [String] {
        switch self {
        case .general:
            ["hover", "hoverHelp", "delay", "banner", "bannerHelp", "launchAtLogin", "loginItems",
             "shortcut", "shortcutHelp", "record", "press", "guide", "startReadingFrom", "word", "line",
             "reset", "resetAll", "introduction", "version", "checkUpdates", "installUpdate", "sourceCode", "GitHub"]
        case .reading:
            ["voice", "provider", "system", "quality", "fullPrecision", "lessMemory", "speed", "preview", "Kokoro", "Siri",
             "voiceLanguage", "basic", "enhanced", "premium", "novelty", "downloadVoices",
             "highlight", "scope", "word", "line", "off", "style", "color", "fill", "opacity", "outline", "underline"]
        case .permissions: ["access", "screen", "accessHelp", "screenHelp", "openSettings"]
        }
    }
    func matches(_ query: String, localize: (String) -> String = L) -> Bool {
        // Some translations put a space before a button’s ellipsis.
        let words = query.split { $0.isWhitespace || $0 == "." || $0 == "…" }
        guard !words.isEmpty else { return true }
        var labels = ([rawValue] + terms).map(localize)
        // Match compounds like “Siri-Stimmen” without indexing unrelated words from the tooltip.
        if self == .reading && query.localizedStandardContains("Siri") {
            labels.append(localize("siriHelp"))
        }
        return words.allSatisfy { word in labels.contains { $0.localizedStandardContains(word) } }
    }
    static func results(for query: String, localize: (String) -> String = L) -> [Page] {
        let title = query.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".…")))
        // The whole name comes first. The settings and the help on other pages can contain it too.
        func rank(_ page: Page) -> Int {
            let names = [[page.rawValue], page.terms.filter { !$0.hasSuffix("Help") }].map { $0.map(localize) }
            return names.firstIndex { $0.contains { $0.localizedCaseInsensitiveCompare(title) == .orderedSame } }
                ?? names.firstIndex { $0.contains { $0.localizedStandardContains(title) } }.map { $0 + names.count } ?? .max
        }
        return allCases.filter { $0.matches(query, localize: localize) }.sorted { rank($0) < rank($1) }
    }
}

@MainActor final class Navigation: ObservableObject {
    // Keep an installation alive across page changes and closing Settings.
    let updates = UpdateChecker()
    @Published var page = Page.general
    @Published var query = ""
    @Published var confirmingReset = false
    @Published var choosingVoice = false

    var findTarget: Notification.Name { choosingVoice ? .findVoice : .findSettings }
    var results: [Page] { Page.results(for: query) }

    func show(_ destination: Page) {
        if !results.contains(destination) { query = "" }
        page = destination
    }
}

struct SearchField: View {
    @Binding var query: String
    let focus: FocusState<Bool>.Binding

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField(L("search"), text: $query).textFieldStyle(.plain).focused(focus)
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill").padding(5).contentShape(.rect) }
                    .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel(L("clearSearch"))
                    .padding(-5) // Clicks also count around the symbol, up to the end of the text.
            }
        }
        .padding(.horizontal, 9).frame(height: 29)
        .background(.quaternary.opacity(0.65), in: Capsule())
    }
}

struct Settings: View {
    @ObservedObject var reader: Reader
    @ObservedObject var navigation: Navigation
    @StateObject private var login = LoginItem()
    @FocusState private var searching: Bool

    var body: some View {
        NavigationSplitView(columnVisibility: .constant(.all)) {
            VStack(spacing: 8) {
                SearchField(query: $navigation.query, focus: $searching)
                    .onSubmit {
                        if !navigation.query.isEmpty, let page = navigation.results.first { navigation.page = page }
                    }
                    .padding(.horizontal, 12)
                List(selection: $navigation.page) {
                    ForEach(navigation.results, id: \.self) { page in
                        Label {
                            Text(L(page.rawValue))
                        } icon: {
                            Image(systemName: page.symbol).font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.white).frame(width: 24, height: 24)
                                .background(page.color.gradient, in: RoundedRectangle(cornerRadius: 6))
                        }
                        .tag(page)
                        .padding(.vertical, 3)
                    }
                }
                .listStyle(.sidebar)
                .overlay {
                    if navigation.results.isEmpty { Text(L("noResults")).foregroundStyle(.secondary) }
                }
                Spacer(minLength: 0)
                HStack(spacing: 8) {
                    Image(nsImage: parrotImage).resizable().accessibilityHidden(true).frame(width: 34, height: 34)
                    Text("parry").font(.system(size: 17, weight: .bold, design: .rounded))
                    Spacer()
                    Text(UpdateRow.installed)
                        .foregroundStyle(.secondary).font(.caption)
                }
                .padding(.horizontal, 18).padding(.bottom, 16)
            }
            .toolbar(removing: .sidebarToggle)
            .navigationSplitViewColumnWidth(min: 205, ideal: 218, max: 285)
        } detail: {
            Form {
                switch navigation.page {
                case .general: general
                case .reading: reading
                case .permissions: permissions
                }
            }
            .formStyle(.grouped)
            // Stays above the settings while they scroll.
            .safeAreaBar(edge: .top) { if navigation.page == .reading { SampleRow(reader: reader).padding(.horizontal, 30) } }
            .navigationTitle(L(navigation.page.rawValue))
            .id(navigation.page)
        }
        .frame(minWidth: 735, minHeight: 465)
        .onChange(of: navigation.page) {
            reader.settingsPageChanged()
            if navigation.page == .permissions { reader.refreshPermissions() }
            if navigation.page == .reading { reader.refreshVoices() }
        }
        .onChange(of: navigation.query) {
            if !navigation.results.contains(navigation.page), let first = navigation.results.first {
                navigation.page = first
            }
        }
        .onExitCommand { navigation.query = ""; searching = false }
        .onReceive(NotificationCenter.default.publisher(for: .findSettings)) { _ in searching = true }
    }

    @ViewBuilder private var general: some View {
        Section {
            Masthead(title: "parry", detail: L("guide"))
            Button(L("introduction")) { NSApp.sendAction(#selector(AppDelegate.showOnboarding), to: nil, from: nil) }
                .buttonStyle(.link)
            UpdateRow(checker: navigation.updates, reader: reader)
        }
        Section {
            ShortcutRow(reader: reader)
            Picker(L("startReadingFrom"), selection: $reader.preferences.startReadingFrom) {
                ForEach(ReadingStart.allCases, id: \.self) { Text(L($0.rawValue)).tag($0) }
            }.pickerStyle(.segmented)
        }
        Section {
            HoverToggle(reader: reader)
            if reader.preferences.hover {
                Level("delay", value: $reader.preferences.delay, range: 0.3...3, step: 0.1, suffix: " s")
            }
            Toggle(isOn: $reader.preferences.banner) { Explanation("banner", "bannerHelp") }
                .accessibilityLabel(L("banner")).accessibilityHint(L("bannerHelp"))
            LoginToggle(login: login)
        }
        if let warning = reader.accessWarning {
            Section {
                link(to: .permissions) {
                    Image(systemName: "hand.raised.fill").foregroundStyle(.blue)
                    Text(warning).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                }
            }
        }
        Section {
            Button(L("resetAll")) {
                reader.finishRecording()
                login.refresh()
                navigation.confirmingReset = true
            }
            .disabled(reader.preferences == Preferences() && reader.shortcutError == nil && !login.isRegistered)
            .alert(L("resetPrompt"), isPresented: $navigation.confirmingReset, presenting: login.isRegistered) { resetLogin in
                Button(role: .cancel) {}
                Button(L("reset"), role: .destructive) {
                    reader.restoreDefaults()
                    if resetLogin { login.setEnabled(false) }
                }
            } message: { resetLogin in
                if resetLogin { Text(L("resetLogin")) }
            }
        }
    }

    @ViewBuilder private var reading: some View {
        Section(L("voice")) {
            VoiceChoice(reader: reader, choosing: $navigation.choosingVoice)
            if reader.preferences.provider == .kokoro {
                Picker(L("quality"), selection: $reader.preferences.quality) {
                    Text(L("fullPrecision")).tag(KokoroQuality.full)
                    Text(L("lessMemory")).tag(KokoroQuality.compact)
                }
            }
            Level("speed", value: $reader.preferences.speed, range: SpeechSpeed.range, step: 0.1, suffix: "×")
        }
        Section(L("highlight")) {
            Picker(L("scope"), selection: $reader.preferences.scope) {
                ForEach(Scope.allCases, id: \.self) { Text(L($0.rawValue)).tag($0) }
            }.pickerStyle(.segmented)
            Group {
                Picker(L("style"), selection: $reader.preferences.style) {
                    ForEach(Mark.allCases, id: \.self) { Text(L($0.rawValue)).tag($0) }
                }
                HStack(spacing: 10) {
                    Text(L("color"))
                    Spacer()
                    ForEach(Tint.palette.indices, id: \.self) { i in
                        let tint = Tint.palette[i]
                        Button { reader.preferences.tint = tint } label: {
                            Circle().fill(tint.color).frame(width: 19, height: 19)
                                .overlay {
                                    if reader.preferences.tint == tint {
                                        Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(Tint.checkmark)
                                    }
                                }
                                .padding(5).contentShape(.rect)
                        }.buttonStyle(.plain)
                        .padding(-5) // Clicks also count around the circle.
                        .accessibilityLabel(Tint.names[i])
                        .accessibilityAddTraits(reader.preferences.tint == tint ? [.isSelected] : [])
                    }
                    ColorPicker(L("color"), selection: Binding(get: { reader.preferences.tint.color },
                                set: { reader.preferences.tint = Tint(color: $0) }), supportsOpacity: false)
                        .labelsHidden().frame(width: 48)
                        .onDisappear(perform: NSColorPanel.closeIfCreated)
                        .onChange(of: reader.preferences.scope == .off, NSColorPanel.closeIfCreated)
                }.accessibilityElement(children: .contain)
                Level("opacity", value: $reader.preferences.effectiveOpacity,
                      range: reader.preferences.opacityRange, step: 0.02, suffix: "%")
            }.disabled(reader.preferences.scope == .off)
        }
    }

    @ViewBuilder private var permissions: some View {
        Section {
            PermissionRow(reader: reader, permission: .access)
            PermissionRow(reader: reader, permission: .screen)
        }
        Section {
            link(to: .general) {
                Text(L("guide")).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Text(reader.preferences.shortcut.description).fontWeight(.semibold)
            }
        }
    }

    private func link(to page: Page, @ViewBuilder content: () -> some View) -> some View {
        Button { navigation.show(page) } label: {
            HStack {
                content()
                Image(systemName: "chevron.forward").foregroundStyle(.secondary)
            }.padding(10).contentShape(.rect)
        }.buttonStyle(.plain)
        .padding(-10) // Clicks also count in the space around the row's content.
    }
}

// The introduction shares these views with Settings.

struct Masthead: View {
    let title: String
    let detail: String

    var body: some View {
        HStack(spacing: 15) {
            Image(nsImage: parrotImage).resizable().accessibilityHidden(true).frame(width: 75, height: 75)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.system(size: 24, weight: .bold, design: .rounded))
                Text(detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }.padding(.vertical, 6)
    }
}

struct ShortcutRow: View {
    @ObservedObject var reader: Reader

    var body: some View {
        HStack {
            Explanation("shortcut", "shortcutHelp")
            Spacer(minLength: 12)
            let label = reader.recording ? L("press") : reader.preferences.shortcut.description
            Button(label) {
                if reader.recording { reader.finishRecording() } else { reader.beginRecording() }
            }
            .font(.system(size: 14, weight: .medium))
            .accessibilityLabel(L("record"))
            .accessibilityValue(label)
            .onReceive(reader.shortcutPrompts) { AccessibilityNotification.Announcement($0).post() }
            .help(L("record"))
            if reader.preferences.shortcut != .standard {
                Button { reader.finishRecording(.standard) } label: { Image(systemName: "arrow.counterclockwise") }
                    .buttonStyle(.borderless).accessibilityLabel(L("reset")).help(L("reset"))
            }
        }
        if let error = reader.shortcutError { Text(error).foregroundStyle(.red) }
    }
}

struct HoverToggle: View {
    @ObservedObject var reader: Reader

    var body: some View {
        Toggle(isOn: $reader.preferences.hover) { Explanation("hover", "hoverHelp") }
            .accessibilityLabel(L("hover")).accessibilityHint(L("hoverHelp"))
    }
}

struct VoiceChoice: View {
    @ObservedObject var reader: Reader
    @Binding var choosing: Bool

    var body: some View {
        Picker(L("provider"), selection: $reader.preferences.provider) {
            Text(L("system")).tag(SpeechProvider.system)
            Text("Kokoro").tag(SpeechProvider.kokoro)
        }
        if reader.provider == reader.preferences.provider {
            VoicePicker(reader: reader, choosing: $choosing)
        } else {
            KokoroDownload(data: reader.kokoro)
        }
        if reader.provider == .kokoro {
            LabeledContent(L("downloaded")) {
                Text(reader.kokoro.model.size.formatted(.byteCount(style: .file)))
                Button(L("remove")) { reader.removeKokoro() }
            }
        }
    }
}

struct SampleRow: View {
    @ObservedObject var reader: Reader

    var body: some View {
        let playing = reader.active != nil
        return VStack(spacing: 0) {
            HStack(spacing: 14) {
                SampleView(reader: reader)
                Button { reader.preview() } label: {
                    // Keep the width, or the text would move when it starts to play.
                    Label(L("preview"), systemImage: "play.fill").opacity(playing ? 0 : 1)
                        .overlay { if playing { Image(systemName: "stop.fill") } }
                }.buttonStyle(.borderedProminent).controlSize(.large)
                .help(L(playing ? "stop" : "preview")).accessibilityLabel(L(playing ? "stop" : "preview"))
            }
            if let feedback = reader.feedback {
                Text(feedback).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.bottom, 12)
            }
        }
    }
}

struct PermissionRow: View {
    @ObservedObject var reader: Reader
    let permission: ReadingPermission
    /// One app is enough for the introduction, which also points out the button.
    var isStep = false

    var body: some View {
        let steps = reader.permissionSteps(permission)
        let key = permission.rawValue
        let deniedApp = permission == .access ? reader.deniedApp : nil
        let symbol = permission == .access ? "accessibility" : "text.viewfinder"
        let openSettings = Button(L("openSettings")) { reader.openPrivacy(permission) }
            .accessibilityLabel(L("openSettings") + ", " + L(key))
        return HStack(alignment: .top, spacing: 14) {
            Image(systemName: deniedApp == nil ? symbol : "exclamationmark.triangle.fill")
                .font(.system(size: 25)).foregroundStyle(deniedApp == nil ? Color.blue : .orange)
                .frame(width: 34).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 7) {
                if let app = deniedApp {
                    Text(L(key))
                    Text(app.warning).font(.headline).fixedSize(horizontal: false, vertical: true)
                } else {
                    Explanation(key, key + "Help")
                }
                if let steps {
                    Text(steps).font(.callout).fixedSize(horizontal: false, vertical: true)
                }
                if deniedApp != nil || isStep && !reader.allowed(permission) {
                    openSettings.buttonStyle(.borderedProminent)
                } else {
                    HStack {
                        openSettings
                        if steps == nil || isStep {
                            Label(L("allowed"), systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        }
                    }
                }
            }
        }.padding(.vertical, 7)
    }
}

extension Notification.Name {
    static let findSettings = Notification.Name("findSettings")
    static let findVoice = Notification.Name("findVoice")
}

private struct Explanation: View {
    let title: String
    let detail: String
    init(_ title: String, _ detail: String) { self.title = title; self.detail = detail }
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(L(title))
            Text(L(detail)).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct Level: View {
    let key: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let suffix: String
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.layoutDirection) private var layoutDirection
    init(_ key: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double, suffix: String) {
        self.key = key; _value = value; self.range = range; self.step = step; self.suffix = suffix
    }
    var body: some View {
        let display = Text(suffix == "%" ? value.formatted(.percent.precision(.fractionLength(0)))
                           : value.formatted(.number.precision(.fractionLength(1))) + suffix)
        // With a step, SwiftUI draws a dot for each one. Dividing keeps 1.2 from becoming 1.2000000000000002.
        let stepped = Binding(get: { value }, set: {
            value = min(max(($0 / step).rounded() / (1 / step), range.lowerBound), range.upperBound)
        })
        HStack {
            Text(L(key)).accessibilityHidden(true)
            Spacer()
            Slider(value: stepped, in: range).frame(maxWidth: 220)
                // Without a step, SwiftUI moves by 5% of the range.
                .onKeyPress(keys: [.leftArrow, .rightArrow, .downArrow, .upArrow]) { press in
                    guard isEnabled else { return .ignored } // It keeps the focus when it's turned off.
                    let isUp = press.key == .upArrow || press.key == (layoutDirection == .leftToRight ? .rightArrow : .leftArrow)
                    stepped.wrappedValue += isUp ? step : -step
                    return .handled
                }
                .accessibilityRepresentation {
                    Slider(value: stepped, in: range, step: step).accessibilityLabel(L(key)).accessibilityValue(display)
                }
            display.monospacedDigit().foregroundStyle(isEnabled ? .primary : .tertiary)
                .frame(minWidth: 51, alignment: .trailing).accessibilityHidden(true)
        }.accessibilityElement(children: .contain)
    }
}
