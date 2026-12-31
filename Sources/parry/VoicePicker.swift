import AVFoundation
import ParryCore
import SwiftUI

// Use the property wrapper. The Command Line Tools don't ship the SwiftUI @State macro.
private typealias ViewState<Value> = State<Value>

extension SpeechVoice {
    fileprivate var sectionKey: String? { isNovelty ? "novelty" : qualityKey }

    private var qualityKey: String? {
        guard let quality else { return nil }
        switch quality {
        case .premium: return "premium"
        case .enhanced: return "enhanced"
        default: return "basic"
        }
    }

    // macOS may already append the reported tier to a downloaded voice's name.
    func baseName(localize: (String) -> String = L) -> String {
        guard quality == .premium || quality == .enhanced, let key = qualityKey else { return name }
        let plain = String(name.unicodeScalars.filter { !$0.properties.isBidiControl })
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let label = localize(key)
        var tiers = [label, key]
        // Thai adds the English tier to distinguish two identical macOS labels.
        if let qualifier = label.range(of: " (\(key))", options: [.anchored, .backwards, .caseInsensitive]) {
            tiers.append(String(label[..<qualifier.lowerBound]))
        }
        for tier in tiers {
            if let suffix = plain.range(of: "(\(tier))", options: [.anchored, .backwards, .caseInsensitive, .widthInsensitive]) {
                let base = plain[..<suffix.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
                if !base.isEmpty { return base }
            }
        }
        return name
    }
}

struct VoiceGroup: Identifiable {
    let id: String
    let title: String
    let voices: [SpeechVoice]

    static func grouped(_ voices: [SpeechVoice], locale: Locale) -> [Self] {
        Dictionary(grouping: voices, by: \.language).map { language, voices in
            Self(id: language, title: locale.localizedString(forIdentifier: language) ?? language, voices: voices)
        }.sorted { $0.title.compare($1.title, locale: locale) == .orderedAscending }
    }

    struct Section: Identifiable {
        let id: String?
        let voices: [SpeechVoice]
    }

    private static func searchTerms(_ query: String) -> [Substring] {
        query.split(whereSeparator: \.isWhitespace).filter { !["·", "-", "–", "—"].contains($0) }
    }

    // Keep provider order for defaults and upgrade suggestions. Only sort the visible rows.
    func sections(matching query: String, defaultVoice: String? = nil, localize: (String) -> String = L) -> [Section] {
        // "Re" can match Reed or Fred, but shouldn't include every Premium voice.
        func matchesLabel(_ word: Substring, _ title: String) -> Bool {
            let term = word.trimmingCharacters(in: .punctuationCharacters)
            return title.split { $0.isWhitespace || $0.isPunctuation }.contains {
                $0.localizedStandardRange(of: term)?.lowerBound == $0.startIndex
            }
        }
        let words = Self.searchTerms(query)
        let tiers = Dictionary(grouping: voices, by: \.sectionKey)
        return [nil, "premium", "enhanced", "basic", "novelty"].compactMap { key in
            guard let options = tiers[key] else { return nil }
            let title = key.map(localize) ?? ""
            let nameWords = words.filter { !matchesLabel($0, title) }
            let matches = options.filter { voice in
                nameWords.allSatisfy { word in
                    rowName(for: voice).localizedStandardContains(word) ||
                        (voice.id == defaultVoice && matchesLabel(word, localize("defaultVoice")))
                }
            }
            guard !matches.isEmpty else { return nil }
            return Section(id: key, voices: matches.sorted {
                let comparison = $0.baseName().localizedStandardCompare($1.baseName())
                return comparison == .orderedSame ? $0.id < $1.id : comparison == .orderedAscending
            })
        }
    }

    static func submittedVoice(for query: String, in sections: [Section]) -> SpeechVoice? {
        guard !searchTerms(query).isEmpty, sections.count == 1, sections.first?.voices.count == 1 else { return nil }
        return sections.first?.voices.first
    }

    func upgrade(for voice: SpeechVoice) -> SpeechVoice? {
        let best = voices.filter { !$0.isNovelty }.max { ($0.quality?.rawValue ?? 0) < ($1.quality?.rawValue ?? 0) }
        guard voice.language == id, let current = voice.quality, let best,
              let quality = best.quality, quality.rawValue > current.rawValue else { return nil }
        let name = voice.baseName()
        return voices.first { !$0.isNovelty && $0.quality == quality && $0.baseName() == name } ?? best
    }

    // macOS can supply multiple variants with the same name and language.
    // Number them by ID so changing the Mac's preferred voice won't renumber them.
    func rowName(for voice: SpeechVoice) -> String {
        var name = voice.baseName()
        let variants = voices.filter { $0.sectionKey == voice.sectionKey && $0.baseName() == name }.map(\.id).sorted()
        if variants.count > 1, let index = variants.firstIndex(of: voice.id) {
            name += " (\((index + 1).formatted()))"
        }
        return name
    }

    func name(for voice: SpeechVoice, includeRegion: Bool = false) -> String {
        var name = rowName(for: voice)
        if includeRegion { name += " · " + title }
        if let key = voice.sectionKey { name += " · " + L(key) }
        return LocalizedApplication.mark + name
    }
}

struct VoicePicker: View {
    static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.Accessibility-Settings.extension?TextToSpeech")!

    @ObservedObject var reader: Reader
    @Binding var choosing: Bool
    @ViewState private var showsSteps = false

    var body: some View {
        let locale = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "en")
        let groups = VoiceGroup.grouped(reader.voices, locale: locale)
        let selection = reader.voice
        let voice = reader.voices.first(where: { $0.id == selection })
        let current = groups.first(where: { $0.id == voice?.language })
        let showSiriHelp = reader.preferences.provider == .system
        if let voice, let current {
            let value = current.name(for: voice, includeRegion: true)
            HStack {
                Text(L("voice")).accessibilityHidden(true)
                if showSiriHelp {
                    Image(systemName: "info.circle")
                        .foregroundStyle(.secondary)
                        .help(L("siriHelp"))
                        .accessibilityHidden(true)
                }
                Spacer()
                Button { choosing = true } label: {
                    Text(value).lineLimit(1).truncationMode(.middle)
                    Image(systemName: "chevron.up.chevron.down").font(.caption)
                }
                .popover(isPresented: $choosing) {
                    VoicePopover(reader: reader, groups: groups, current: current)
                }
                .onDisappear { choosing = false }
                .accessibilityLabel(L("voice"))
                .accessibilityValue(value)
                .accessibilityHint(L("siriHelp"), isEnabled: showSiriHelp)
            }.accessibilityElement(children: .contain)
        }
        if showSiriHelp {
            guidance(for: voice, in: current)
        }
    }

    @ViewBuilder private func guidance(for voice: SpeechVoice?, in group: VoiceGroup?) -> some View {
        let upgrade = voice.flatMap { group?.upgrade(for: $0) }
        let hasPremium = voice?.quality == .premium || upgrade?.quality == .premium
        let enhancedOnly = voice?.quality == .enhanced && !hasPremium
        if voice?.quality != .premium && !enhancedOnly {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: hasPremium ? "waveform.circle.fill" : "arrow.down.circle.fill")
                    .font(.title2).foregroundStyle(.tint).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    Text(L("tryPremium")).font(.headline).fixedSize(horizontal: false, vertical: true)
                    if !hasPremium { steps }
                    if let group, let upgrade {
                        let useVoice = Button(String(format: L("useVoice"), group.name(for: upgrade))) {
                            reader.voice = upgrade.id
                        }
                        if hasPremium {
                            useVoice.buttonStyle(.borderedProminent)
                        } else {
                            ViewThatFits(in: .horizontal) {
                                HStack { openSettings; useVoice }
                                VStack(alignment: .leading) { openSettings; useVoice }
                            }
                        }
                    } else {
                        openSettings
                    }
                }
            }.padding(.vertical, 3)
        }
        if hasPremium || enhancedOnly {
            DisclosureGroup(isExpanded: $showsSteps) {
                steps
                openSettings
            } label: {
                // On its own, the group only reacts to its arrow.
                Button { withAnimation { showsSteps.toggle() } } label: {
                    Text(L(enhancedOnly ? "tryPremium" : "downloadVoices"))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 14).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .padding(.vertical, -14) // Clicks also count in the space around the row's text.
            }
        }
    }

    private var steps: some View {
        Text(L("voiceSteps")).font(.callout).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var openSettings: some View {
        Button(L("openSettings")) { NSWorkspace.shared.open(Self.settingsURL) }
            .buttonStyle(.borderedProminent)
            .accessibilityHint(L("voiceSteps"))
    }
}

struct VoicePopover: View {
    @ObservedObject var reader: Reader
    let groups: [VoiceGroup]
    let current: VoiceGroup
    @Environment(\.dismiss) private var dismiss
    @ViewState private var language: String?
    @ViewState private var query = ""
    @ViewState private var highlightedID: String?
    @FocusState private var searching: Bool
    @FocusState private var browsing: Bool

    private var defaultVoice: String? { reader.preferences.provider == .kokoro ? reader.voices.first?.id : nil }

    var body: some View {
        let group = groups.first { $0.id == language } ?? current
        // Nobody has to know the region of a voice to find it.
        let found = group.sections(matching: query, defaultVoice: defaultVoice).isEmpty ? groups : [group]
        let sections = found.flatMap { $0.sections(matching: query, defaultVoice: defaultVoice) }
        let options = sections.flatMap(\.voices)
        // Another language replaces the rows while the list has focus. Start over at the current or first voice.
        let chosen = reader.availableVoice(highlightedID)
        let highlighted = !browsing ? nil : options.first { $0.id == chosen }
            ?? options.first { query.isEmpty && $0.id == reader.voice } ?? options.first
        VStack(spacing: 0) {
            HStack {
                SearchField(query: $query, focus: $searching)
                    .onKeyPress(.downArrow) {
                        // Input methods use Down to choose a candidate.
                        let composing = (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() == true
                        guard !composing, !sections.isEmpty else { return .ignored }
                        browsing = true
                        return .handled
                    }
                    .onSubmit {
                        if let match = VoiceGroup.submittedVoice(for: query, in: sections) { select(match) }
                    }
                Picker(L("voiceLanguage"), selection: Binding(get: { group.id }, set: { language = $0 })) {
                    ForEach(groups) { Text($0.title).tag($0.id) }
                }
                .labelsHidden().pickerStyle(.menu).frame(maxWidth: 200)
            }
            .padding(12)
            Divider()
            ScrollViewReader { list in
                List(selection: Binding(get: { highlighted?.id }, set: { highlightedID = $0 })) {
                    ForEach(found) { match in
                        let isElsewhere = match.id != group.id
                        ForEach(match.sections(matching: query, defaultVoice: defaultVoice)) { section in
                            Section {
                                ForEach(section.voices) { option in
                                    row(option, group: match, includeRegion: isElsewhere).tag(option.id)
                                }
                            } header: {
                                let title = [isElsewhere ? match.title : nil, section.id.map { L($0) }].compactMap(\.self)
                                if !title.isEmpty { Text(title.joined(separator: " · ")) }
                            }
                        }
                    }
                }
                .focused($browsing)
                .onChange(of: browsing) { highlightedID = nil }
                .onChange(of: reader.voices) { highlightedID = chosen }
                // The list follows the arrow keys itself. In the center, no section title covers the row.
                .onChange(of: highlighted?.id) { _, id in if let id, id != chosen { list.scrollTo(id, anchor: .center) } }
            }
            .onKeyPress(keys: [.return, .space], phases: .down) { press in
                guard let voice = highlighted else { return .ignored }
                if press.key == .space { reader.preview(voice) } else { select(voice) }
                return .handled
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .overlay {
                if sections.isEmpty { Text(L("noResults")).foregroundStyle(.secondary) }
            }
            // The list covers the one below the sample.
            if let feedback = reader.feedback {
                Divider()
                Text(feedback).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true).padding(12)
            }
        }
        .frame(width: 400, height: 380)
        .onAppear { searching = true; stopPreview() }
        .onReceive(reader.$feedback.dropFirst().compactMap { $0 }) { AccessibilityNotification.Announcement($0).post() }
        .onReceive(NotificationCenter.default.publisher(for: .findVoice)) { _ in searching = true }
        .onChange(of: group.id) { query = ""; highlightedID = nil; stopPreview() }
        .onChange(of: query) { stopPreview() }
        .onExitCommand { dismiss() }
        .onDisappear { stopPreview() }
    }

    private func row(_ voice: SpeechVoice, group: VoiceGroup, includeRegion: Bool) -> some View {
        let selected = voice.id == reader.voice
        let playing = voice.id == reader.previewVoice
        let isDefault = voice.id == defaultVoice
        let name = group.name(for: voice, includeRegion: includeRegion) + (isDefault ? " · " + L("defaultVoice") : "")
        return HStack {
            Button { select(voice) } label: {
                HStack {
                    Image(systemName: "checkmark").opacity(selected ? 1 : 0)
                    Text(group.rowName(for: voice))
                    Spacer()
                    if isDefault {
                        Text(L("defaultVoice")).font(.callout).foregroundStyle(.secondary)
                    }
                }
                .frame(minHeight: 28).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(name)
            .accessibilityAddTraits(selected ? .isSelected : [])
            Button { reader.preview(voice) } label: {
                Image(systemName: playing ? "stop.fill" : "play.fill").frame(width: 26, height: 26)
            }
            .buttonStyle(.borderless)
            .help(L(playing ? "stop" : "preview"))
            .accessibilityLabel(L(playing ? "stop" : "preview") + " " + name)
        }
    }

    private func select(_ voice: SpeechVoice) {
        reader.voice = voice.id
        dismiss()
    }

    private func stopPreview() {
        if reader.previewVoice != nil { reader.stop() }
        reader.clearPlaybackFeedback()
    }
}
