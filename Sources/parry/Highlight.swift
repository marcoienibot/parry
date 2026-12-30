import AppKit
import ParryCore
import SwiftUI

extension Passage {
    /// Text from an image is measured before reading. A Japanese voice can report several of its words at once, also around
    /// the end of a line. Then only mark the ones before it.
    func bounds(for range: NSRange, scope: Scope) -> CGRect? {
        guard scope != .off else { return nil }
        let line = lines.first { NSIntersectionRange($0.range, range).length > 0 }
        let spoken = line.map { NSIntersectionRange($0.range, range) } ?? range
        let boxes = scope == .word ? words.filter { NSIntersectionRange($0.range, spoken).length > 0 } : []
        // Vision can have boxes for only some of the words.
        return boxes.first.map { boxes.reduce($0.rect) { $0.union($1.rect) } } ?? line?.rect
    }
}

struct Marker: View {
    let preferences: Preferences
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.displayScale) private var scale
    private let box = RoundedRectangle(cornerRadius: 4)

    var body: some View {
        let color = preferences.tint.color.opacity(preferences.effectiveOpacity)
        switch preferences.style {
        case .fill:
            box.fill(color).overlay { edge(1) }
        case .outline:
            box.strokeBorder(color, lineWidth: 2).overlay { edge(1 / scale) }
        case .underline:
            // Only at the bottom. At the top the edge would cut the tails of small letters.
            color.overlay(alignment: .bottom) {
                if contrast == .increased { VStack(spacing: 0) { Color.white; Color.black }.frame(height: 2 / scale) }
            }.clipShape(Capsule()).frame(height: 3).frame(maxHeight: .infinity, alignment: .bottom)
        }
    }

    /// Black beside white stands out on light and dark pages.
    @ViewBuilder private func edge(_ width: CGFloat) -> some View {
        if contrast == .increased {
            box.strokeBorder(.white, lineWidth: width + 1 / scale).overlay { box.strokeBorder(.black, lineWidth: width) }
        }
    }
}

/// Draws over other apps without taking clicks or keyboard focus.
final class OverlayPanel: NSPanel {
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
    private var hiding: Task<Void, Never>?

    /// Hide it after a while unless it's shown again.
    func show(_ rect: CGRect, with preferences: Preferences, lasting: Duration? = nil) {
        guard !rect.isEmpty, !rect.isInfinite, let height = NSScreen.screens.first?.frame.height else { return hide() }
        hiding?.cancel()
        hiding = lasting.map { time in
            Task { [weak self] in
                try? await Task.sleep(for: time)
                if !Task.isCancelled { self?.hide() }
            }
        }
        guard rect != current || preferences != drawn else { return }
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
        hiding?.cancel()
        if current != nil { panel.orderOut(nil) }
        current = nil
    }
}

/// A short message beside the pointer. Without it, a shortcut that finds nothing looks broken.
@MainActor final class Notice {
    private lazy var panel = {
        let panel = OverlayPanel()
        // Otherwise text recognition could read it aloud.
        panel.sharingType = .none
        return panel
    }()
    private var next: Task<Void, Never>?
    private(set) var text: String?

    /// If speech doesn't start soon, say that it's coming. Fade in so that a voice starting
    /// right after doesn't make it flash. VoiceOver would talk over that voice.
    func showLoading() {
        next?.cancel()
        next = Task { [weak self] in
            try? await Task.sleep(for: .seconds(0.7))
            guard let self, !Task.isCancelled else { return }
            self.panel.alphaValue = 0
            self.place(L("reading"), symbol: "waveform", at: NSEvent.mouseLocation)
            self.panel.animator().alphaValue = 1
        }
    }

    private func place(_ message: String, symbol: String, at pointer: CGPoint) {
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(pointer, $0.frame, false) }) ?? .main else { return }
        let view = NSHostingView(rootView: NoticeLabel(text: message, symbol: symbol))
        panel.contentView = view
        panel.setFrame(Self.frame(view.fittingSize, at: pointer, in: screen.visibleFrame), display: true)
        panel.orderFrontRegardless()
        text = message
    }

    func show(_ message: String, at pointer: CGPoint = NSEvent.mouseLocation) {
        panel.alphaValue = 1
        place(message, symbol: "speaker.slash.fill", at: pointer)
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
            .announcement: message, .priority: NSAccessibilityPriorityLevel.high.rawValue
        ])
        next?.cancel()
        next = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(2, Double(message.count) / 15)))
            if !Task.isCancelled { self?.hide() }
        }
    }

    func hide() {
        next?.cancel()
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
    let text, symbol: String
    var body: some View {
        Label(text, systemImage: symbol)
            .font(.callout.weight(.medium))
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(Color(nsColor: .windowBackgroundColor), in: .capsule)
            .overlay { Capsule().strokeBorder(.separator) }
            .shadow(color: .black.opacity(0.25), radius: 5, y: 2)
            .padding(10)
            .fixedSize()
    }
}
