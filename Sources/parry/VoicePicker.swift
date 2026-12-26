import AVFoundation
import ParryCore
import SwiftUI

extension SpeechVoice {
    fileprivate var qualityKey: String? {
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
            // Sort only the menu. The provider's first voice remains the default.
            let sorted = voices.sorted {
                if $0.isNovelty != $1.isNovelty { return !$0.isNovelty }
                return ($0.quality?.rawValue ?? 0) > ($1.quality?.rawValue ?? 0)
            }
            return Self(id: language, title: locale.localizedString(forIdentifier: language) ?? language, voices: sorted)
        }.sorted { $0.title.compare($1.title, locale: locale) == .orderedAscending }
    }

    func upgrade(for voice: SpeechVoice) -> SpeechVoice? {
        guard voice.language == id, let current = voice.quality, let best = voices.first, !best.isNovelty,
              let quality = best.quality, quality.rawValue > current.rawValue else { return nil }
        let name = voice.baseName()
        return voices.first { !$0.isNovelty && $0.quality == quality && $0.baseName() == name } ?? best
    }

    // macOS can supply multiple variants with the same name and language.
    // Number them by ID so changing the Mac's preferred voice won't renumber them.
    func name(for voice: SpeechVoice, includeRegion: Bool = false) -> String {
        var name = voice.baseName()
        let variants = voices.filter { $0.quality == voice.quality && $0.baseName() == name }.map(\.id).sorted()
        if variants.count > 1, let index = variants.firstIndex(of: voice.id) {
            name += " (\((index + 1).formatted()))"
        }
        if includeRegion { name += " · " + title }
        if let key = voice.qualityKey { name += " · " + L(key) }
        return name
    }
}

struct VoicePicker: View {
    static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.Accessibility-Settings.extension?TextToSpeech")!

    let provider: SpeechProvider
    let voices: [SpeechVoice]
    @Binding var selection: String

    var body: some View {
        let locale = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "en")
        let groups = VoiceGroup.grouped(voices, locale: locale)
        let voice = voices.first(where: { $0.id == selection })
        let current = groups.first(where: { $0.id == voice?.language })
        if let voice, let current {
            let value = current.name(for: voice, includeRegion: true)
            let showSiriHelp = provider == .system
            HStack {
                Text(L("voice")).accessibilityHidden(true)
                if showSiriHelp {
                    Image(systemName: "info.circle")
                        .foregroundStyle(.secondary)
                        .help(L("siriHelp"))
                        .accessibilityHidden(true)
                }
                Spacer()
                Menu {
                    ForEach(groups) { group in
                        Menu(group.title) {
                            ForEach(group.voices) { option in
                                Toggle(group.name(for: option), isOn: Binding(
                                    get: { selection == option.id },
                                    set: { _ in selection = option.id }
                                ))
                            }
                        }
                    }
                } label: {
                    Text(value).lineLimit(1).truncationMode(.middle)
                }
                .accessibilityLabel(L("voice"))
                .accessibilityValue(value)
                .accessibilityHint(L("siriHelp"), isEnabled: showSiriHelp)
            }.accessibilityElement(children: .contain)
        }
        if provider == .system {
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
                            selection = upgrade.id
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
            DisclosureGroup(L(enhancedOnly ? "tryPremium" : "downloadVoices")) {
                steps
                openSettings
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
