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

/// Draws over other apps without taking clicks or keyboard focus.
private final class OverlayPanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        animationBehavior = .none
    }
}

@MainActor final class Highlight {
    private lazy var panel = OverlayPanel()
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

/// A short message beside the pointer. Without it, a shortcut that finds nothing looks broken.
@MainActor final class Notice {
    private lazy var panel = OverlayPanel()
    private var hiding: Task<Void, Never>?
    private(set) var text: String?

    func show(_ message: String, at pointer: CGPoint = NSEvent.mouseLocation) {
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(pointer, $0.frame, false) }) ?? .main else { return }
        let view = NSHostingView(rootView: NoticeLabel(text: message))
        panel.contentView = view
        panel.setFrame(Self.frame(view.fittingSize, at: pointer, in: screen.visibleFrame), display: true)
        panel.orderFrontRegardless()
        text = message
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
            .announcement: message, .priority: NSAccessibilityPriorityLevel.high.rawValue
        ])
        hiding?.cancel()
        hiding = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(2, Double(message.count) / 15)))
            if !Task.isCancelled { self?.hide() }
        }
    }

    func hide() {
        hiding?.cancel()
        if text != nil { panel.orderOut(nil) }
        text = nil
    }

    /// Below the pointer, or above it at the bottom of the screen.
    static func frame(_ size: CGSize, at pointer: CGPoint, in screen: CGRect) -> CGRect {
        let x = max(screen.minX, min(pointer.x - size.width / 2, screen.maxX - size.width))
        let below = min(pointer.y - 14, screen.maxY) - size.height
        return CGRect(origin: CGPoint(x: x, y: below < screen.minY ? max(pointer.y + 4, screen.minY) : below), size: size)
    }
}

private struct NoticeLabel: View {
    let text: String
    var body: some View {
        Label(text, systemImage: "speaker.slash.fill")
            .font(.callout.weight(.medium))
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(Color(nsColor: .windowBackgroundColor), in: .capsule)
            .overlay { Capsule().strokeBorder(.separator) }
            .shadow(color: .black.opacity(0.25), radius: 5, y: 2)
            .padding(10)
            .fixedSize()
    }
}
