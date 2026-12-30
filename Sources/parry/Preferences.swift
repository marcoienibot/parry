import AppKit
import ParryCore
import SwiftUI

func L(_ key: String) -> String {
    Bundle.main.localizedString(forKey: key, value: nil, table: nil)
}

enum Scope: String, Codable, CaseIterable { case word, line, off }
enum ReadingStart: String, Codable, CaseIterable { case word, line }
enum Mark: String, Codable, CaseIterable { case fill, outline, underline }

struct Tint: Codable, Equatable {
    let r, g, b: Double
    init(_ r: Double, _ g: Double, _ b: Double) { self.r = r; self.g = g; self.b = b }
    init(color: Color) {
        let rgb = NSColor(color).usingColorSpace(.sRGB) ?? .systemYellow
        self.init(rgb.redComponent, rgb.greenComponent, rgb.blueComponent)
    }
    var color: Color { Color(red: r, green: g, blue: b) }
    static let checkmark = Color.black
    static let palette = [
        Tint(1, 0.75, 0.03), Tint(0.06, 0.77, 0.54), Tint(0.04, 0.66, 1),
        Tint(0.57, 0.35, 1), Tint(1, 0.25, 0.41)
    ]
    /// The names of the palette. macOS calls its green “bright blue green” and its purple “indigo”, so these are
    /// similar colors with a plain name.
    static let names = [
        Tint(0.8, 0.8, 0.15), Tint(0.05, 0.65, 0), Tint(0.3, 0.4, 1), Tint(0.7, 0.35, 0.95), Tint(1, 0.3, 0.35)
    ].map { NSColor($0.color).accessibilityName }
}

struct Preferences: Codable, Equatable {
    var hover = false
    var delay = 0.8
    var banner = true
    /// Where the banner was moved to, for each display
    var bannerPlaces: [String: BannerPlace] = [:]
    var shortcut = Shortcut.standard
    var startReadingFrom = ReadingStart.word
    var providerID = SpeechProvider.system.rawValue
    var voices: [String: String] = [:]
    var quality = KokoroQuality.full
    var speed = 1.0
    var scope = Scope.word
    var style = Mark.fill
    var tint = Tint.palette[0]
    /// For Fill
    var opacity = 0.42
    /// For the outline and the underline. They are thin, so they start in the full color.
    var lineOpacity = 1.0

    init() {}

    // Decode fields independently so adding a control in an update, or
    // removing an old option, preserves the user's other choices.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        hover = (try? c.decode(Bool.self, forKey: .hover)) ?? hover
        delay = (try? c.decode(Double.self, forKey: .delay)) ?? delay
        banner = (try? c.decode(Bool.self, forKey: .banner)) ?? banner
        bannerPlaces = (try? c.decode([String: BannerPlace].self, forKey: .bannerPlaces)) ?? bannerPlaces
        shortcut = (try? c.decode(Shortcut.self, forKey: .shortcut)) ?? shortcut
        startReadingFrom = (try? c.decode(ReadingStart.self, forKey: .startReadingFrom)) ?? startReadingFrom
        providerID = (try? c.decode(String.self, forKey: .providerID)) ?? providerID
        if SpeechProvider(rawValue: providerID) == nil { providerID = SpeechProvider.system.rawValue }
        voices = (try? c.decode([String: String].self, forKey: .voices)) ?? voices
        quality = (try? c.decode(KokoroQuality.self, forKey: .quality)) ?? quality
        speed = (try? c.decode(Double.self, forKey: .speed)) ?? speed
        scope = (try? c.decode(Scope.self, forKey: .scope)) ?? scope
        style = (try? c.decode(Mark.self, forKey: .style)) ?? style
        tint = (try? c.decode(Tint.self, forKey: .tint)) ?? tint
        opacity = (try? c.decode(Double.self, forKey: .opacity)) ?? opacity
        // Older versions had one opacity for all styles. Above 50%, or if it was changed for a line, keep it for the lines.
        let isForLines = opacity > 0.5 || style != .fill && opacity != 0.42
        lineOpacity = (try? c.decode(Double.self, forKey: .lineOpacity)) ?? (isForLines ? opacity : lineOpacity)
    }

    var provider: SpeechProvider {
        get { SpeechProvider(rawValue: providerID) ?? .system }
        set { providerID = newValue.rawValue }
    }

    // Fill sits over the text, so keep it translucent.
    var opacityRange: ClosedRange<Double> { 0.1...(style == .fill ? 0.5 : 1) }
    var effectiveOpacity: Double {
        get { style == .fill ? min(opacity, 0.5) : lineOpacity }
        set { if style == .fill { opacity = newValue } else { lineOpacity = newValue } }
    }

    static func load(from store: UserDefaults = .standard) -> Preferences {
        guard let data = store.data(forKey: "reading"),
              var value = try? JSONDecoder().decode(Self.self, from: data) else { return .init() }
        value.speed = SpeechSpeed.clamped(value.speed)
        value.delay = min(3, max(0.3, value.delay))
        value.opacity = min(1, max(0.1, value.opacity))
        value.lineOpacity = min(1, max(0.1, value.lineOpacity))
        return value
    }

    func save(to store: UserDefaults = .standard) {
        store.set(try? JSONEncoder().encode(self), forKey: "reading")
    }
}
