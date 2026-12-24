import AppKit
import SwiftUI

/// The preview uses TextKit's actual glyph bounds, including joined letters and
/// right-to-left scripts. Its marker is the same view as the floating highlight.
struct SampleView: NSViewRepresentable {
    let text: String
    let preferences: Preferences
    let range: NSRange?

    func makeNSView(context: Context) -> SampleText { SampleText() }
    func updateNSView(_ view: SampleText, context: Context) {
        view.update(text, preferences: preferences, range: range)
    }
}

final class SampleText: NSView {
    private let storage = NSTextStorage()
    private let layoutManager = NSLayoutManager()
    private let container = NSTextContainer(size: .zero)
    private let marker = NSHostingView(rootView: Marker(preferences: Preferences()))
    private var follow = Scope.word
    private var target = NSRange()
    private var origin = CGPoint.zero
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        storage.addLayoutManager(layoutManager)
        layoutManager.addTextContainer(container)
        addSubview(marker)
    }
    required init?(coder: NSCoder) { nil }

    func update(_ text: String, preferences: Preferences, range: NSRange?) {
        if storage.string != text {
            let style = NSMutableParagraphStyle()
            style.alignment = .center
            storage.setAttributedString(NSAttributedString(string: text, attributes: [
                .font: NSFont.systemFont(ofSize: 20, weight: .medium),
                .foregroundColor: NSColor.labelColor, .paragraphStyle: style
            ]))
        }
        follow = preferences.scope
        target = range ?? storage.doubleClick(at: storage.length / 2)
        marker.rootView = Marker(preferences: preferences)
        needsLayout = true
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        container.size = bounds.size
        layoutManager.ensureLayout(for: container)
        let used = layoutManager.usedRect(for: container)
        origin = CGPoint(x: 0, y: floor((bounds.height - used.height) / 2))
        guard follow != .off, target.length > 0, NSMaxRange(target) <= storage.length else {
            marker.isHidden = true
            return
        }
        let glyphs = layoutManager.glyphRange(forCharacterRange: target, actualCharacterRange: nil)
        let rect = follow == .line
            ? layoutManager.lineFragmentUsedRect(forGlyphAt: glyphs.location, effectiveRange: nil)
            : layoutManager.boundingRect(forGlyphRange: glyphs, in: container)
        marker.frame = rect.offsetBy(dx: 0, dy: origin.y).insetBy(dx: -2, dy: -1).integral
        marker.isHidden = false
    }

    override func draw(_ dirtyRect: NSRect) {
        layoutManager.drawGlyphs(forGlyphRange: layoutManager.glyphRange(for: container), at: origin)
    }
}
