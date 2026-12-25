import AppKit
import ScreenCaptureKit
import Testing
@testable import ParryCore
@testable import parry

/// An opt-in integration test for an unlocked desktop. Limit the crop to our
/// own test window. No permission prompts, saving images, or clipboard access.
@Test(.enabled(if: ProcessInfo.processInfo.environment["PARRY_SCREEN_TEST"] == "1"))
@MainActor func screenKitReadsARealWindowAndPositionsTheOverlay() async throws {
    _ = NSApplication.shared
    try #require(CGPreflightScreenCaptureAccess())
    let screen = try #require(NSScreen.screens.first)
    let frame = CGRect(x: screen.frame.midX - 330, y: screen.frame.midY - 80, width: 660, height: 160)
    let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.backgroundColor = .white
    let label = NSTextField(labelWithString: "A green parrot flies over the sea.")
    label.textColor = .black
    label.font = NSFont.systemFont(ofSize: 28)
    label.alignment = .center
    label.frame = CGRect(x: 0, y: 58, width: frame.width, height: 44)
    window.contentView?.addSubview(label)
    window.orderFrontRegardless()
    defer { window.close() }
    window.display()
    try await Task.sleep(for: .milliseconds(300))
    let point = CGPoint(x: screen.frame.midX, y: screen.frame.midY - 4)
    // A desktop crop is not deterministic if another window covers the test.
    // Ask ScreenCaptureKit for precisely this window, even while occluded.
    let content = try await SCShareableContent.currentProcess
    let own = try #require(content.windows.first { $0.windowID == CGWindowID(window.windowNumber) })
    let filter = SCContentFilter(desktopIndependentWindow: own)
    let config = SCScreenshotConfiguration()
    config.showsCursor = false
    config.ignoreShadows = true
    config.dynamicRange = .sdr
    let output = try await SCScreenshotManager.captureScreenshot(contentFilter: filter, configuration: config)
    let image = try #require(output.sdrImage)
    let result = try CaptureOCR.read(image: image, in: own.frame, at: point)
    let passage = try #require(result)
    #expect(passage.text.contains("green parrot"))
    let range = (passage.text as NSString).range(of: "parrot")
    let rect = try #require(passage.bounds(for: range, scope: .word))
    let highlighter = Highlight()
    defer { highlighter.hide() }
    var preferences = Preferences()
    preferences.opacity = 0.6
    highlighter.show(rect, with: preferences)
    try await Task.sleep(for: .milliseconds(200))
    let panel = try #require(NSApp.windows.compactMap { $0 as? NSPanel }.first {
        $0.isVisible && $0.ignoresMouseEvents && $0.level == .floating
    })
    #expect(abs(panel.frame.midX - rect.midX) < 1)
    #expect(abs(screen.frame.height - panel.frame.midY - rect.midY) < 1)
    #expect(!panel.canBecomeKey)
    #expect(panel.contentView?.bounds.width ?? 0 > 10)
    highlighter.hide()
    #expect(!panel.isVisible)
}
