import AppKit
import ParryCore
import SwiftUI

extension Passage {
    func bounds(for range: NSRange, scope: Scope) -> CGRect? {
        guard scope != .off, range.location != NSNotFound else { return nil }
        // A host can provide precise bounds for only some of the words.
        if scope == .word, let word = bounds(for: range, in: words) { return word }
        return bounds(for: range, in: lines)
    }

    private func bounds(for range: NSRange, in boxes: [TextBox]) -> CGRect? {
        // Text boxes are sorted by UTF-16 offset, even in a right-to-left script.
        var lower = 0, upper = boxes.count
        while lower < upper {
            let mid = (lower + upper) / 2
            if NSMaxRange(boxes[mid].range) <= range.location { lower = mid + 1 }
            else { upper = mid }
        }
        guard lower < boxes.count, NSIntersectionRange(boxes[lower].range, range).length > 0 else { return nil }
        // A spoken word may straddle an inline link or a style change.
        // Only join boxes covered by this callback, never a neighboring word.
        var previous = boxes[lower]
        var rect = previous.rect
        for next in boxes.dropFirst(lower + 1) {
            guard next.range.location == NSMaxRange(previous.range),
                  NSIntersectionRange(next.range, range).length > 0,
                  TextBox.areNeighbors(previous.rect, next.rect) else { break }
            rect = rect.union(next.rect)
            previous = next
        }
        return rect
    }
}

struct Marker: View {
    let preferences: Preferences
    var body: some View {
        let color = preferences.tint.color.opacity(preferences.effectiveOpacity)
        switch preferences.style {
        case .fill:
            RoundedRectangle(cornerRadius: 4).fill(color)
        case .outline:
            RoundedRectangle(cornerRadius: 4).strokeBorder(color, lineWidth: 2)
        case .underline:
            Capsule().fill(color).frame(height: 3).frame(maxHeight: .infinity, alignment: .bottom)
        }
    }
}

@MainActor final class Highlight {
    private lazy var panel: NSPanel = {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: true)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.hidesOnDeactivate = false
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        p.animationBehavior = .none
        return p
    }()
    private var current: CGRect?
    private var drawn: Preferences?

    func show(_ rect: CGRect, with preferences: Preferences) {
        guard rect != current || preferences != drawn, !rect.isEmpty, !rect.isInfinite,
              let height = NSScreen.screens.first?.frame.height else { return }
        let frame = CGRect(x: rect.minX, y: height - rect.maxY, width: rect.width, height: rect.height)
            .insetBy(dx: -2, dy: -1).integral
        if preferences != drawn {
            panel.contentView = NSHostingView(rootView: Marker(preferences: preferences))
            drawn = preferences
        }
        panel.setFrame(frame, display: true)
        if current == nil { panel.orderFrontRegardless() }
        current = rect
    }

    func hide() {
        if current != nil { panel.orderOut(nil) }
        current = nil
    }
}
