import AppKit
import ParryCore
import SwiftUI

struct SampleView: NSViewRepresentable {
    @ObservedObject var reader: Reader

    func makeNSView(context: Context) -> SampleText {
        let view = SampleText(frame: .zero)
        view.reader = reader
        view.isEditable = false
        view.isSelectable = true
        view.drawsBackground = false
        view.isVerticallyResizable = false
        view.textContainerInset = NSSize(width: 0, height: 12)
        view.addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .mouseMoved,
            .mouseEnteredAndExited, .inVisibleRect], owner: view))
        return view
    }

    func updateNSView(_ view: SampleText, context: Context) {
        reader.sampleView = view
        view.update(reader.sample, preferences: reader.preferences, range: reader.previewRange,
                    isReading: reader.active != nil)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView view: SampleText, context: Context) -> CGSize? {
        // A stack also proposes no, zero and infinite width, to see how flexible the view is.
        guard let width = proposal.width, width > 0, width.isFinite else { return nil }
        return CGSize(width: width, height: view.height(for: width))
    }
}

/// Keep the sample selectable. It exercises the same range-to-screen mapping
/// as other apps, including before the user grants cross-app access.
final class SampleText: NSTextView {
    weak var reader: Reader?
    private let marker = PreviewMarker(rootView: Marker(preferences: Preferences()))
    private var target: NSRange?
    private var follow = Scope.word

    private func track(_ event: NSEvent) {
        guard let window, let height = NSScreen.screens.first?.frame.height else { return }
        let p = window.convertPoint(toScreen: event.locationInWindow)
        reader?.sampleMoved(to: CGPoint(x: p.x, y: height - p.y))
    }

    override func mouseMoved(with event: NSEvent) { super.mouseMoved(with: event); track(event) }
    override func mouseEntered(with event: NSEvent) { super.mouseEntered(with: event); track(event) }
    override func mouseExited(with event: NSEvent) { super.mouseExited(with: event); reader?.resetHover() }
    override func mouseDown(with event: NSEvent) {
        reader?.resetHover()
        super.mouseDown(with: event)
        if let up = NSApp.currentEvent, up.type == .leftMouseUp,
           bounds.contains(convert(up.locationInWindow, from: nil)) { track(up) }
    }

    // Otherwise, Return takes the focus off the sample instead of pressing the window's default button.
    override func keyDown(with event: NSEvent) {
        if window?.performKeyEquivalent(with: event) != true { super.keyDown(with: event) }
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        // Loading the sample also moves the selection, but doesn't outdate a message.
        if window?.firstResponder === self { reader?.clearPlaybackFeedback() }
    }

    func update(_ text: String, preferences: Preferences, range: NSRange?, isReading: Bool) {
        guard let storage = textStorage else { return }
        if storage.string != text {
            let style = NSMutableParagraphStyle()
            style.alignment = .center
            // Otherwise, a line can end in the middle of a Korean word.
            style.lineBreakStrategy = .standard
            storage.setAttributedString(NSAttributedString(string: text, attributes: [
                .font: NSFont.systemFont(ofSize: 20, weight: .medium),
                .foregroundColor: NSColor.labelColor, .paragraphStyle: style
            ]))
            setSelectedRange(NSRange(location: 0, length: 0))
        }
        if marker.superview == nil { addSubview(marker) }
        follow = preferences.scope
        // The example would look like the wrong word while the voice loads.
        target = range ?? (isReading || storage.length == 0 ? nil : storage.previewWord)
        marker.rootView = Marker(preferences: preferences)
        needsLayout = true
    }

    func height(for width: CGFloat) -> CGFloat {
        guard let layoutManager, let textContainer else { return 0 }
        let size = textContainer.size
        defer { textContainer.size = size }
        textContainer.size.width = width
        layoutManager.ensureLayout(for: textContainer)
        return ceil(layoutManager.usedRect(for: textContainer).height) + 2 * textContainerInset.height
    }

    override func layout() {
        super.layout()
        guard let layoutManager, let textContainer, follow != .off, let target,
              target.length > 0, NSMaxRange(target) <= string.utf16.count else {
            marker.isHidden = true
            return
        }
        layoutManager.ensureLayout(for: textContainer)
        let glyphs = layoutManager.glyphRange(forCharacterRange: target, actualCharacterRange: nil)
        let rect = follow == .line
            ? layoutManager.lineFragmentUsedRect(forGlyphAt: glyphs.location, effectiveRange: nil)
                .offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
            : self.rect(for: target)
        marker.frame = rect.insetBy(dx: -2, dy: -1).integral
        marker.isHidden = false
    }

    /// Where the text is laid out. Accessibility frames and boundingRect also make room for
    /// ink that sticks out, which covers the neighboring words in scripts such as Hindi or Arabic.
    private func rect(for range: NSRange) -> CGRect {
        var rect = CGRect.null
        guard let layoutManager, let textContainer else { return rect }
        layoutManager.enumerateEnclosingRects(
            forGlyphRange: layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil),
            withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: textContainer
        ) { part, _ in rect = rect.union(part) }
        return rect.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
    }

    func passage(at point: CGPoint?, detail: CaptureDetail) -> Passage? {
        guard let window, window.isVisible, !isHiddenOrHasHiddenAncestor,
              let height = NSScreen.screens.first?.frame.height else { return nil }
        func frame(_ range: NSRange) -> CGRect? {
            let area = self.rect(for: range)
            guard !area.isEmpty else { return nil }
            let rect = window.convertToScreen(convert(area, to: nil))
            return CGRect(x: rect.minX, y: height - rect.maxY, width: rect.width, height: rect.height)
        }
        func line(_ index: Int) -> NSRange? {
            guard index < string.utf16.count else { return nil }
            let number = accessibilityLine(for: index)
            guard number >= 0, number != NSNotFound else { return nil }
            return accessibilityRange(forLine: number)
        }
        let range = accessibilitySelectedTextRange()
        if range.length > 0, let selected = accessibilitySelectedText(), !selected.isEmpty {
            return Passage(text: selected, isSelection: true)
        }
        guard let point else { return Passage(text: string) }
        let cursor = accessibilityRange(for: NSPoint(x: point.x, y: height - point.y))
        guard let row = line(cursor.location), let raw = accessibilityString(for: row) else { return nil }
        let passage = CaptureLayout.pointed(at: point, line: row, raw: raw, detail: detail, character: cursor.location,
                                            textFrom: { (self.string as NSString).substring(from: $0) }, bounds: frame)
        return passage?.startingAtPointedWord()
    }

    /// A reading takes the selection, or everything from the pointed word on.
    func range(of passage: Passage) -> NSRange {
        let length = passage.text.utf16.count
        return passage.isSelection ? selectedRange() : NSRange(location: string.utf16.count - length, length: length)
    }
}

private extension NSAttributedString {
    /// The first word from the middle on. The middle itself can be a space.
    var previewWord: NSRange {
        let rest = NSRange(location: length / 2, length: length - length / 2)
        let letter = (string as NSString).rangeOfCharacter(from: .alphanumerics, range: rest)
        return letter.length > 0 ? doubleClick(at: letter.location) : letter
    }
}

final class PreviewMarker: NSHostingView<Marker> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
