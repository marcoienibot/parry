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
