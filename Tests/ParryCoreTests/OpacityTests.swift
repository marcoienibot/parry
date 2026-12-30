import SwiftUI
import Testing
@testable import ParryCore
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

@Test func fillAndTheLineStylesKeepTheirOwnOpacity() {
    var preferences = Preferences()
    func check(_ fill: Double, _ line: Double, _ comment: Comment? = nil) {
        #expect(Mark.allCases.map { preferences.style = $0; return preferences.effectiveOpacity } == [fill, line, line], comment)
    }
    check(0.42, 1)
    preferences.effectiveOpacity = 0.9
    preferences.style = .fill
    // An arrow key at the end of the slider writes the same value again.
    preferences.effectiveOpacity = 0.5
    check(0.5, 0.9)

    // Older versions shared one value.
    let store = TestDefaults()
    for (style, saved, fill, line) in [("outline", 0.42, 0.42, 1), ("outline", 0.5, 0.5, 0.5), ("underline", 0.3, 0.3, 0.3),
                                       ("outline", 0.9, 0.5, 0.9), ("fill", 0.3, 0.3, 1), ("fill", 0.9, 0.5, 0.9)] {
        store.set(Data(#"{"style":"\#(style)","opacity":\#(saved)}"#.utf8), forKey: "reading")
        preferences = .load(from: store)
        check(fill, line, "\(style) \(saved)")
        preferences.save(to: store)
        preferences = .load(from: store)
        check(fill, line, "\(style) \(saved) saved again")
    }
}

@Test @MainActor func aPausedMarkerFollowsTheOpacityOfItsStyle() async throws {
    _ = NSApplication.shared
    let engine = SpeechEngine(), voice = SilentSynthesizer()
    engine.synthesizer = voice
    let reader = Reader(store: TestDefaults(), checkAccess: { _ in true }, speech: engine)
    defer { reader.stop() }
    reader.preferences.provider = .system
    reader.preferences.banner = false
    reader.preferences.style = .outline
    // Off the screen
    let word = TextBox(range: NSRange(location: 0, length: 6), rect: CGRect(x: -9000, y: -9000, width: 60, height: 20))
    reader.lookup(for: .shortcut) { .found(Passage(text: "Parrot", words: [word])) }
    try #require(try await eventually { !voice.queue.isEmpty })
    engine.speechSynthesizer(voice, willSpeakRangeOfSpeechString: word.range, utterance: voice.queue[0])
    var drawn: Double? {
        NSApp.windows.lazy.filter(\.isVisible).compactMap { ($0.contentView as? NSHostingView<Marker>)?.rootView.preferences.effectiveOpacity }.first
    }
    #expect(try await eventually { drawn == 1 })
    reader.togglePause()
    reader.preferences.effectiveOpacity = 0.6
    #expect(reader.isPaused && drawn == 0.6)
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

@Test(arguments: Mark.allCases) @MainActor func theMarkerHasAnEdgeWithIncreasedContrast(style: Mark) throws {
    func luminance(_ color: NSColor) throws -> Double {
        let rgb = try #require(color.usingColorSpace(.sRGB))
        func linear(_ x: Double) -> Double { x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent) + 0.0722 * linear(rgb.blueComponent)
    }
    /// The highest contrast with the page in a line down through the marker
    func contrast(_ tint: Tint, _ opacity: Double, on page: Double, _ setting: ColorSchemeContrast, scale: Double) throws -> Double {
        var preferences = Preferences()
        preferences.style = style
        preferences.tint = tint
        preferences.opacity = opacity
        let renderer = ImageRenderer(content: Marker(preferences: preferences).frame(width: 60, height: 20)
            .background(Color(white: page)).environment(\._colorSchemeContrast, setting))
        renderer.scale = scale
        let image = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
        // The round corners leave the page visible.
        let back = try luminance(#require(image.colorAt(x: 0, y: 0)))
        return try (0..<image.pixelsHigh).map { y in
            let shade = try luminance(#require(image.colorAt(x: image.pixelsWide / 2, y: y)))
            return (max(shade, back) + 0.05) / (min(shade, back) + 0.05)
        }.max()!
    }
    for scale in [1.0, 2] {
        for tint in Tint.palette + [Tint(0, 0, 0), Tint(1, 1, 1)] {
            for page in [0, 0.25, 0.5, 1] {
                for opacity in [0.1, 1] {
                    #expect(try contrast(tint, opacity, on: page, .increased, scale: scale) >= 3, "\(tint) \(opacity) \(page) \(scale)")
                }
            }
        }
        #expect(try contrast(Tint.palette[0], 1, on: 1, .standard, scale: scale) < 3)
    }
}

private final class Setting: ObservableObject {
    @Published var value: Double
    @Published var isOff = false
    init(_ value: Double) { self.value = value }
}

private struct LevelForm: View {
    @ObservedObject var setting: Setting
    let range: ClosedRange<Double>, step: Double
    var body: some View { Form { Level("speed", value: $setting.value, range: range, step: step, suffix: "×") }.formStyle(.grouped).disabled(setting.isOff) }
}

@Test(arguments: [(0.3...3, 0.1, .leftToRight), (SpeechSpeed.range, 0.1, .rightToLeft), (0.1...0.5, 0.02, .leftToRight),
                  (0.1...1, 0.02, .rightToLeft)] as [(ClosedRange<Double>, Double, LayoutDirection)])
@MainActor func slidersMoveInStepsWithoutADotForEachOne(range: ClosedRange<Double>, step: Double, direction: LayoutDirection) async throws {
    if !NSApplication.shared.isRunning { NSApp.finishLaunching() }
    let setting = Setting(range.upperBound)
    let view = NSHostingView(rootView: LevelForm(setting: setting, range: range, step: step).environment(\.layoutDirection, direction))
    let window = NSWindow(contentRect: CGRect(x: 150, y: 200, width: 500, height: 100), styleMask: .borderless,
                          backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.alphaValue = 0
    window.contentView = view
    window.orderFrontRegardless()
    defer { window.close() }
    try await Task.sleep(for: .milliseconds(300))
    let slider = try #require(elements().first { $0.role == kAXSliderRole })
    #expect(slider.value(kAXDescriptionAttribute) as? String == L("speed"))

    // With the knob at one end, only dots could be below the rest of the track.
    var frame = try #require(slider.frame)
    frame.origin.x -= window.frame.minX
    frame.origin.y -= try #require(NSScreen.screens.first).frame.height - window.frame.maxY
    let image = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: image)
    let scale = CGFloat(image.pixelsWide) / view.bounds.width
    let shades = try stride(from: (frame.minX + 30) * scale, to: (frame.maxX - 30) * scale, by: 1).map { x in
        try #require(image.colorAt(x: Int(x), y: Int((frame.midY + 7) * scale))?.usingColorSpace(.deviceRGB)).brightnessComponent
    }
    #expect(shades.max()! - shades.min()! < 0.02)

    let count = Int(((range.upperBound - range.lowerBound) / step).rounded())
    let steps = (0...count).map { ((range.lowerBound + Double($0) * step) * 100).rounded() / 100 }
    func check(_ name: String, down: () throws -> Void, up: () throws -> Void) rethrows {
        for _ in 0...count { try down() }
        #expect(setting.value == range.lowerBound, "\(name)")
        #expect(try (0...count).map { _ in defer { try? up() }; return setting.value } == steps, "\(name)")
        #expect(setting.value == range.upperBound, "\(name)")
    }
    let node = try #require(nodes(in: view).first { $0.value(forKey: "accessibilityRole") as? String == kAXSliderRole })
    check("VoiceOver", down: { node.perform(NSSelectorFromString("accessibilityPerformDecrement")) },
          up: { node.perform(NSSelectorFromString("accessibilityPerformIncrement")) })

    // SwiftUI's own view for the slider's focus. It also takes keys while keyboard navigation is off.
    func views(in view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
    window.makeFirstResponder(try #require(views(in: view).first { "\(type(of: $0))".contains("KeyViewProxy") }))
    func press(_ key: Int) throws {
        let character = String(try #require(UnicodeScalar(key)))
        window.sendEvent(try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.function, .numericPad], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: character, charactersIgnoringModifiers: character,
            isARepeat: false, keyCode: 0)))
        view.layoutSubtreeIfNeeded()
    }
    let (left, right) = (NSLeftArrowFunctionKey, NSRightArrowFunctionKey)
    let (back, forward) = direction == .leftToRight ? (left, right) : (right, left)
    try check("Left and right", down: { try press(back) }, up: { try press(forward) })
    try check("Up and down", down: { try press(NSDownArrowFunctionKey) }, up: { try press(NSUpArrowFunctionKey) })
    setting.isOff = true
    try await Task.sleep(for: .milliseconds(100))
    try press(back)
    #expect(setting.value == range.upperBound, "A slider keeps the focus when it's turned off")
}
