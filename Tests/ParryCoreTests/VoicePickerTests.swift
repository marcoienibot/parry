import AVFoundation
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
    #expect(us.name(for: us.voices[0]) == "Heart")
    #expect(us.upgrade(for: us.voices[0]) == nil)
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

private func macVoice(_ id: String, _ quality: AVSpeechSynthesisVoiceQuality, name: String = "Alex",
                      language: String = "en-US", novelty: Bool = false) -> SpeechVoice {
    SpeechVoice(id: id, name: name, language: language, phonemizer: "", quality: quality, isNovelty: novelty)
}

@Test func macVoiceMenuRanksAndLabelsTiersAndNumbersOnlyIdenticalVariants() throws {
    let basic = macVoice("compact", .default)
    let duplicate = macVoice("super-compact", .default)
    let novelty = macVoice("novelty", .default, name: "Bells", novelty: true)
    let enhanced = macVoice("enhanced", .enhanced)
    let premium = macVoice("premium", .premium)
    let voices = [basic, novelty, enhanced, duplicate, premium]
    let locale = Locale(identifier: "en")
    let group = try #require(VoiceGroup.grouped(voices, locale: locale).first)
    #expect(group.voices == [premium, enhanced, basic, duplicate, novelty])
    #expect(group.name(for: premium) == "Alex · " + L("premium"))
    #expect(group.name(for: enhanced, includeRegion: true) == "Alex · " + group.title + " · " + L("enhanced"))
    #expect(group.name(for: basic).hasSuffix(L("basic")))
    #expect(group.name(for: basic) != group.name(for: duplicate))
    let reordered = try #require(VoiceGroup.grouped(voices.reversed(), locale: locale).first)
    #expect(reordered.name(for: basic) == group.name(for: basic))
}

@Test func macVoiceNamesRemoveOnlyTheReportedQualitySuffix() {
    let enhanced = macVoice("e", .enhanced, name: "Samantha (Enhanced)")
    let premium = macVoice("p", .premium, name: "Ava (Premium)")
    #expect(enhanced.baseName(localize: { _ in "Améliorée" }) == "Samantha")
    #expect(premium.baseName() == "Ava")
    #expect(macVoice("jp", .enhanced, name: "京子（拡張）").baseName(localize: { _ in "拡張" }) == "京子")
    let arabic = macVoice("ar", .enhanced, name: "ليلى \u{200F}(\u{200F}محسّن)\u{200F}")
    #expect(arabic.baseName(localize: { _ in "محسّن" }) == "ليلى")
    #expect(macVoice("f", .premium, name: "Ava（ｐＲＥＭＩＵＭ）").baseName() == "Ava")
    #expect(macVoice("m", .enhanced, name: "Alex (Premium)").baseName() == "Alex (Premium)")
    #expect(macVoice("b", .default, name: "Alex (Basic)").baseName() == "Alex (Basic)")
    #expect(macVoice("n", .premium, name: "Alex (US) (Premium)").baseName() == "Alex (US)")
    #expect(macVoice("x", .premium, name: "Alex (Premium) II").baseName() == "Alex (Premium) II")
}

@Test func macVoiceNamesMatchLocalizedSystemTiers() throws {
    let thai = try translationTable("th")
    for quality in [AVSpeechSynthesisVoiceQuality.enhanced, .premium] {
        let voice = macVoice("th", quality, name: "Kanya (คุณภาพสูง)")
        #expect(voice.baseName(localize: { thai[$0] ?? $0 }) == "Kanya")
    }
    let slovenian = try translationTable("sl")
    let voice = macVoice("sl", .enhanced, name: "Alex (Izboljšano)")
    #expect(voice.baseName(localize: { slovenian[$0] ?? $0 }) == "Alex")
}

@Test func macVoiceNamesWithAndWithoutTierSuffixMatchAndKeepStableNumbers() throws {
    let basic = macVoice("basic", .default, name: "Samantha")
    let enhanced = macVoice("1", .enhanced, name: "Samantha (Enhanced)")
    let duplicate = macVoice("2", .enhanced, name: "Samantha")
    let other = macVoice("3", .enhanced, name: "Ava")
    let voices = [basic, other, enhanced, duplicate]
    let group = try #require(VoiceGroup.grouped(voices, locale: .current).first)
    #expect(group.upgrade(for: basic) == enhanced)
    #expect(group.name(for: enhanced) == "Samantha (\(1.formatted())) · " + L("enhanced"))
    #expect(group.name(for: duplicate) == "Samantha (\(2.formatted())) · " + L("enhanced"))
    let reordered = try #require(VoiceGroup.grouped(voices.reversed(), locale: .current).first)
    #expect(reordered.name(for: enhanced) == group.name(for: enhanced))
}

@Test func macVoiceSuggestionPrefersPremiumThenMatchingNameWithinRegion() throws {
    let basic = macVoice("compact", .default)
    let enhanced = macVoice("enhanced", .enhanced)
    let premium = macVoice("premium", .premium, name: "Ava")
    let matching = macVoice("matching", .premium)
    let otherRegion = macVoice("uk", .premium, language: "en-GB")
    let novelty = macVoice("novelty", .premium, novelty: true)
    func group(_ options: [SpeechVoice]) throws -> VoiceGroup {
        let groups = VoiceGroup.grouped([basic, otherRegion, novelty] + options, locale: .current)
        return try #require(groups.first { $0.id == basic.language })
    }
    let none = try group([])
    #expect(none.upgrade(for: basic) == nil)
    let fallback = try group([enhanced])
    #expect(fallback.upgrade(for: basic) == enhanced)
    #expect(fallback.upgrade(for: enhanced) == nil)
    let available = try group([enhanced, premium])
    #expect(available.upgrade(for: basic) == premium)
    #expect(available.upgrade(for: enhanced) == premium)
    #expect(available.upgrade(for: premium) == nil)
    let multiple = try group([enhanced, premium, matching])
    #expect(multiple.upgrade(for: basic) == matching)
}
