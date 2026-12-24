import AppKit
import ParryCore
import SwiftUI

func L(_ key: String) -> String {
    Bundle.main.localizedString(forKey: key, value: nil, table: nil)
}

enum Scope: String, Codable, CaseIterable { case word, line, off }
enum Mark: String, Codable, CaseIterable { case fill, outline, underline }

struct Tint: Codable, Equatable {
    let r, g, b: Double
    init(_ r: Double, _ g: Double, _ b: Double) { self.r = r; self.g = g; self.b = b }
    init(color: Color) {
        let rgb = NSColor(color).usingColorSpace(.sRGB) ?? .systemYellow
        self.init(rgb.redComponent, rgb.greenComponent, rgb.blueComponent)
    }
    var color: Color { Color(red: r, green: g, blue: b) }
    static let palette = [
        Tint(1, 0.75, 0.03), Tint(0.06, 0.77, 0.54), Tint(0.04, 0.66, 1),
        Tint(0.57, 0.35, 1), Tint(1, 0.25, 0.41)
    ]
}

struct Preferences: Codable, Equatable {
    var hover = false
    var delay = 0.8
    var shortcut = Shortcut.standard
    var providerID = SpeechProvider.kokoro.rawValue
    var voices: [String: String] = [:]
    var speed = 1.0
    var scope = Scope.word
    var style = Mark.fill
    var tint = Tint.palette[0]
    var opacity = 0.42

    var provider: SpeechProvider {
        get { SpeechProvider(rawValue: providerID) ?? .kokoro }
        set { providerID = newValue.rawValue }
    }

    static func load(from store: UserDefaults = .standard) -> Preferences {
        guard let data = store.data(forKey: "reading"),
              var value = try? JSONDecoder().decode(Self.self, from: data) else { return .init() }
        value.speed = min(1.6, max(0.6, value.speed))
        value.delay = min(3, max(0.3, value.delay))
        value.opacity = min(1, max(0.1, value.opacity))
        return value
    }

    func save(to store: UserDefaults = .standard) {
        store.set(try? JSONEncoder().encode(self), forKey: "reading")
    }
}
