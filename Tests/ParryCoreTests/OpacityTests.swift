import Foundation
import Testing
@testable import parry

@Test func fillKeepsTheDefaultAndLowerOpacities() {
    var preferences = Preferences()
    #expect(preferences.effectiveOpacity == 0.42)
    preferences.effectiveOpacity = 0.24
    #expect(preferences.opacity == 0.24)
    #expect(preferences.effectiveOpacity == 0.24)
}

@Test func opaqueSavedFillStaysTranslucentWithoutReducingOtherStyles() throws {
    let saved = Data(#"{"style":"fill","opacity":1}"#.utf8)
    var preferences = try JSONDecoder().decode(Preferences.self, from: saved)
    for style in [Mark.outline, .underline] {
        #expect(preferences.opacityRange == 0.1...0.5)
        #expect(preferences.effectiveOpacity == 0.5)
        preferences.style = style
        #expect(preferences.opacityRange == 0.1...1)
        #expect(preferences.effectiveOpacity == 1)
        preferences.style = .fill
    }
}

@Test func checkmarkHasEnoughContrastOnEverySwatch() {
    func luminance(_ tint: Tint) -> Double {
        func linear(_ x: Double) -> Double { x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(tint.r) + 0.7152 * linear(tint.g) + 0.0722 * linear(tint.b)
    }
    let mark = luminance(Tint(color: Tint.checkmark))
    for swatch in Tint.palette {
        let color = luminance(swatch)
        #expect((max(mark, color) + 0.05) / (min(mark, color) + 0.05) >= 3)
    }
}
