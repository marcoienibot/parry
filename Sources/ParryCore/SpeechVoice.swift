import AVFoundation
import Foundation

public enum SpeechProvider: String, CaseIterable, Sendable {
    case kokoro, system
}

public enum KokoroQuality: String, Codable, CaseIterable, Sendable {
    case full, compact
}

public struct SpeechVoice: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let language: String
    let phonemizer: String
    public internal(set) var quality: AVSpeechSynthesisVoiceQuality?
    public internal(set) var isNovelty = false

    // IDs match the pinned ONNX model's id2speaker metadata. The eSpeak voice
    // names aren't always BCP 47 tags. Mandarin uses a separate dictionary.
    static let kokoro: [SpeechVoice] = {
        var result: [SpeechVoice] = []
        func add(_ locale: String, _ phonemizer: String, _ start: Int, _ names: String) {
            for (offset, name) in names.split(separator: " ").enumerated() {
                result.append(SpeechVoice(id: String(start + offset), name: String(name),
                                          language: locale, phonemizer: phonemizer))
            }
        }
        add("en-US", "en-us", 3, "Heart")
        add("en-US", "en-us", 0, "Alloy Aoede Bella")
        add("en-US", "en-us", 4, "Jessica Kore Nicole Nova River Sarah Sky Adam Echo Eric Fenrir Liam Michael Onyx Puck Santa")
        add("en-GB", "en", 20, "Alice Emma Isabella Lily Daniel Fable George Lewis")
        add("es", "es", 28, "Dora Alex")
        add("es", "es", 53, "Santa")
        add("fr", "fr", 30, "Siwis")
        add("hi", "hi", 31, "Alpha Beta Omega Psi")
        add("it", "it", 35, "Sara Nicola")
        // Omit Japanese. This frontend interprets kanji as Chinese characters.
        add("pt-BR", "pt-br", 42, "Dora Alex Santa")
        add("zh-CN", "en-us", 45, "Xiaobei Xiaoni Xiaoxiao Xiaoyi Yunjian Yunxi Yunxia Yunyang")
        return result
    }()

    static func installed() -> [SpeechVoice] {
        let preferred = AVSpeechSynthesisVoice(language: AVSpeechSynthesisVoice.currentLanguageCode())?.identifier
        return AVSpeechSynthesisVoice.speechVoices().map {
            SpeechVoice(id: $0.identifier, name: $0.name, language: $0.language, phonemizer: "",
                        quality: $0.quality, isNovelty: $0.voiceTraits.contains(.isNoveltyVoice))
        }.sorted {
            if ($0.id == preferred) != ($1.id == preferred) { return $0.id == preferred }
            return ($0.language, $0.name) < ($1.language, $1.name)
        }
    }
}
