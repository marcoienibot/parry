import AppKit
import ParryCore
import Testing
@testable import parry

/// An AppKit text view supplies real local accessibility ranges without
/// asking for access to any other application.
@Test @MainActor func sampleSelectionAlwaysWinsOverThePointedLine() throws {
    _ = NSApplication.shared
    let frame = CGRect(x: 90, y: 120, width: 680, height: 125)
    let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.alphaValue = 0
    let sample = SampleText(frame: CGRect(origin: .zero, size: frame.size))
    sample.isEditable = false
    sample.isSelectable = true
    let text = "A bird flies past the window.\nA second line with café and a 🦜."
    sample.update(text, preferences: Preferences(), range: nil, externalMarker: true)
    window.contentView = sample
    window.orderFrontRegardless()
    defer { window.close() }
    let screen = try #require(NSScreen.screens.first)
    let word = sample.accessibilityFrame(for: NSRange(location: 2, length: 4))
    let point = CGPoint(x: word.midX, y: screen.frame.height - word.midY)
    let selection = (text as NSString).range(of: "café and a 🦜")
    sample.setSelectedRange(selection)
    let selected = try #require(sample.passage(at: point, detail: .words))
    #expect(selected.isSelection)
    #expect(selected.text == "café and a 🦜")
    #expect(selected.words.first?.range == NSRange(location: 0, length: 4))
    #expect(selected.lines.count == 1)
    #expect(selected.lines.first!.rect.minY > point.y)
    #expect(sample.passage(at: nil, detail: .lines)?.words.isEmpty == true)
    sample.setSelectedRange(NSRange(location: 0, length: 0))
    let hovered = try #require(sample.passage(at: point, detail: .words))
    #expect(!hovered.isSelection)
    #expect(hovered.text.trimmingCharacters(in: .newlines) == "A bird flies past the window.")
    #expect(hovered.words[1].rect.contains(point))
    #expect(sample.passage(at: .zero, detail: .words) == nil)
}
