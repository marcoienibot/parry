import AVFoundation
import Foundation

public enum SpeechProvider: String, CaseIterable, Sendable {
    case kokoro, system
}

public enum KokoroQuality: String, Codable, CaseIterable, Sendable {
    case full, compact
}

/// The app contains the helper, its language data and settings. The voices and a model are installed on request,
/// into one folder per quality.
public struct KokoroFiles: Sendable {
    public let helper: URL
    public let resources: URL
    public let data: URL

    public init(contents: URL = Bundle.main.bundleURL.appendingPathComponent("Contents"),
                data: URL = .applicationSupportDirectory.appending(components: Bundle.main.bundleIdentifier ?? "parry", "Kokoro")) {
        helper = contents.appendingPathComponent("Helpers/parry-speech")
        resources = contents.appendingPathComponent("Resources/Kokoro")
        self.data = data
    }

    public func folder(for quality: KokoroQuality) -> URL { data.appending(path: quality.rawValue) }

    static let voicesSize = 28_200_960

    public func isInstalled(_ quality: KokoroQuality) -> Bool {
        func size(_ name: String) -> Int {
            let file = try? folder(for: quality).appending(path: name).resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            return file?.isRegularFile == true ? file?.fileSize ?? 0 : 0
        }
        return size("voices.bin") == Self.voicesSize && size(quality == .full ? "model.ort" : "model.int8.onnx") > 0
    }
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

    /// The first voice is for the first of these languages that has one, or else Heart, also for British English.
    static func kokoro(for languages: [String]) -> [SpeechVoice] {
        let codes = languages.lazy.map(SpeechLanguage.code)
        let first = codes.compactMap { code in kokoro.first { SpeechLanguage.code($0.language) == code } }.first ?? kokoro[0]
        return [first] + kokoro.filter { $0 != first }
    }

    /// The first voice is for the first of these languages that has one, or else for English.
    static func installed(for languages: [String] = Locale.preferredLanguages,
                          current: String = AVSpeechSynthesisVoice.currentLanguageCode(), among known: [SpeechVoice]? = nil) -> [SpeechVoice] {
        func code(_ voice: AVSpeechSynthesisVoice?) -> Substring? { voice?.language.prefix { $0 != "-" } }
        let first = (languages + ["en-US"]).lazy.compactMap { AVSpeechSynthesisVoice(language: $0) }.first
        // macOS knows the right region for its current language, but falls back to Arabic.
        let regional = AVSpeechSynthesisVoice(language: current)
        let preferred = (code(regional) == code(first) ? regional : first)?.identifier
        return (known ?? AVSpeechSynthesisVoice.speechVoices().map {
            SpeechVoice(id: $0.identifier, name: $0.name, language: $0.language, phonemizer: "",
                        quality: $0.quality, isNovelty: $0.voiceTraits.contains(.isNoveltyVoice))
        }).sorted {
            if ($0.id == preferred) != ($1.id == preferred) { return $0.id == preferred }
            return ($0.language, $0.name) < ($1.language, $1.name)
        }
    }
}
