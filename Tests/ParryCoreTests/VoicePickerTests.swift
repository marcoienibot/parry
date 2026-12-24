import Foundation
import Testing
@testable import ParryCore
@testable import parry

@Test func voiceGroupsKeepRegionalVariantsAndProviderOrder() throws {
    let voices = SpeechVoice.kokoro
    let locale = Locale(identifier: "it")
    let groups = VoiceGroup.grouped(voices, locale: locale)
    #expect(groups.count == 8)
    for group in groups {
        #expect(group.voices == voices.filter { $0.language == group.id })
        #expect(group.title == locale.localizedString(forIdentifier: group.id))
    }
    let us = try #require(groups.first { $0.id == "en-US" })
    let uk = try #require(groups.first { $0.id == "en-GB" })
    #expect(us.title != uk.title)
    #expect(us.voices.first?.name == "Heart")
    let italian = try #require(groups.first { $0.id == "it" })
    #expect(italian.voices.map(\.name) == ["Sara", "Nicola"])
}

@Test func voiceGroupsSortByDisplayLanguageAndDistinguishDuplicateNames() throws {
    let voices = ["es", "it", "fr", "it"].enumerated().map { index, language in
        SpeechVoice(id: String(index), name: "Alex", language: language, phonemizer: "")
    }
    let locale = Locale(identifier: "en")
    let groups = VoiceGroup.grouped(voices, locale: locale)
    #expect(groups.map(\.id) == ["fr", "it", "es"])
    let french = try #require(groups.first { $0.id == "fr" })
    #expect(french.name(for: voices[2]) == "Alex")
    let italian = try #require(groups.first { $0.id == "it" })
    #expect(italian.name(for: voices[1]) != italian.name(for: voices[3]))
    let reordered = try #require(VoiceGroup.grouped(voices.reversed(), locale: locale).first { $0.id == "it" })
    #expect(reordered.name(for: voices[1]) == italian.name(for: voices[1]))
}
