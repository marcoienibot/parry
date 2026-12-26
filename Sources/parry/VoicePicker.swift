import ParryCore
import SwiftUI

struct VoiceGroup: Identifiable {
    let id: String
    let title: String
    let voices: [SpeechVoice]

    static func grouped(_ voices: [SpeechVoice], locale: Locale) -> [Self] {
        Dictionary(grouping: voices, by: \.language).map { language, voices in
            Self(id: language, title: locale.localizedString(forIdentifier: language) ?? language, voices: voices)
        }.sorted { $0.title.compare($1.title, locale: locale) == .orderedAscending }
    }

    // macOS can supply multiple variants with the same name and language.
    // Number them by ID so changing the Mac's preferred voice won't renumber them.
    func name(for voice: SpeechVoice) -> String {
        let variants = voices.filter { $0.name == voice.name }.map(\.id).sorted()
        guard variants.count > 1, let index = variants.firstIndex(of: voice.id) else { return voice.name }
        return "\(voice.name) (\((index + 1).formatted()))"
    }
}

struct VoicePicker: View {
    let provider: SpeechProvider
    let voices: [SpeechVoice]
    @Binding var selection: String

    var body: some View {
        let locale = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "en")
        let groups = VoiceGroup.grouped(voices, locale: locale)
        if let voice = voices.first(where: { $0.id == selection }),
           let current = groups.first(where: { $0.id == voice.language }) {
            let value = "\(current.name(for: voice)) · \(current.title)"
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
    }
}
