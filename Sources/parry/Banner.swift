import AppKit
import ColorSync
import ParryCore
import SwiftUI

/// Where the banner is on a display: a fraction of the room to move in, and a multiple of its usual size.
struct BannerPlace: Codable, Equatable {
    let x, y, width, height: Double
}

/// Moves and resizes the banner within a display, like the one of bradipo.
struct BannerLayout {
    typealias Edge = NSCursor.FrameResizePosition
    /// The screen without the menu bar and the Dock
    let screen: CGRect
    let usual = BannerCard.size

    private func size(_ width: CGFloat, _ height: CGFloat, within limit: CGSize) -> CGSize {
        CGSize(width: min(limit.width, max(usual.width * 0.75, width)), height: min(limit.height, max(usual.height * 0.75, height)))
    }

    /// At first, it's at the bottom, away from the text that people usually read.
    func frame(for place: BannerPlace?) -> CGRect {
        let size = size(usual.width * (place?.width ?? 1), usual.height * (place?.height ?? 1), within: screen.size)
        let room = CGSize(width: screen.width - size.width, height: screen.height - size.height)
        let x = place.map { room.width * min(1, max(0, $0.x)) } ?? (room.width / 2).rounded()
        let y = place.map { room.height * min(1, max(0, $0.y)) } ?? min(22, room.height)
        return CGRect(origin: CGPoint(x: screen.minX + x, y: screen.minY + y), size: size)
    }

    func place(of frame: CGRect) -> BannerPlace {
        BannerPlace(x: (frame.minX - screen.minX) / max(1, screen.width - frame.width),
                    y: (frame.minY - screen.minY) / max(1, screen.height - frame.height),
                    width: frame.width / usual.width, height: frame.height / usual.height)
    }

    /// Without an edge, a drag moves the banner.
    func drag(_ frame: CGRect, by delta: CGVector, from edge: Edge?) -> CGRect {
        guard let edge = edge?.rawValue else {
            return CGRect(origin: CGPoint(x: max(screen.minX, min(frame.minX + delta.dx, screen.maxX - frame.width)),
                                          y: max(screen.minY, min(frame.minY + delta.dy, screen.maxY - frame.height))), size: frame.size)
        }
        let isLeft = edge & Edge.left.rawValue != 0, isBottom = edge & Edge.bottom.rawValue != 0
        let dx = isLeft ? -delta.dx : edge & Edge.right.rawValue != 0 ? delta.dx : 0
        let dy = isBottom ? -delta.dy : edge & Edge.top.rawValue != 0 ? delta.dy : 0
        let limit = CGSize(width: isLeft ? frame.maxX - screen.minX : screen.maxX - frame.minX,
                           height: isBottom ? frame.maxY - screen.minY : screen.maxY - frame.minY)
        let size = size(frame.width + dx, frame.height + dy, within: limit)
        return CGRect(origin: CGPoint(x: isLeft ? frame.maxX - size.width : frame.minX,
                                      y: isBottom ? frame.maxY - size.height : frame.minY), size: size)
    }

    /// The edge or corner to resize from at a point, measured from the lower left. Elsewhere, the banner moves.
    static func edge(at point: CGPoint, in size: CGSize) -> Edge? {
        let right = size.width - point.x, top = size.height - point.y
        // Leave a straight part of each edge, also on the smallest banner.
        let corner = min(20, size.width / 3, size.height / 3)
        let reach = min(point.x, right) < corner && min(point.y, top) < corner ? corner : 8
        let x = min(point.x, right) < reach ? (point.x < right ? Edge.left : .right).rawValue : 0
        let y = min(point.y, top) < reach ? (point.y < top ? Edge.bottom : .top).rawValue : 0
        return Edge(rawValue: x | y)
    }
}

enum BannerButton { case previous, playPause, next, slower, faster, stop }

@MainActor final class BannerState: ObservableObject {
    @Published var speed = 1.0
    @Published var isPaused = false
    @Published var hovered: BannerButton?
    @Published var pressed: BannerButton?
    /// Where the buttons are, from the top left
    var frames = [BannerButton: CGRect]()

    func isEnabled(_ button: BannerButton) -> Bool {
        let range = SpeechSpeed.range
        return button == .slower ? speed > range.lowerBound : button == .faster ? speed < range.upperBound : true
    }
}

/// The controls for a reading, which float over the other apps. They never take the keyboard focus.
@MainActor final class Banner {
    private let press: (BannerButton) -> Void, entered: () -> Void, moved: (String, BannerPlace) -> Void
    private lazy var view = {
        let view = BannerView(rootView: BannerCard(state: BannerState(), press: press))
        view.entered = entered
        return view
    }()
    private lazy var panel = {
        let panel = OverlayPanel()
        panel.ignoresMouseEvents = false
        panel.acceptsMouseMovedEvents = true
        panel.allowsToolTipsWhenApplicationIsInactive = true
        panel.hasShadow = true
        // The marker of a word that the banner partly covers stays below it.
        panel.level = .floating + 1
        // Text recognition should read what's behind it.
        panel.sharingType = .none
        panel.title = "parry"
        panel.contentView = view
        return panel
    }()
    /// The display it's on, or nil while it's hidden
    private var display: String?
    private var isShown: Bool { display != nil }

    init(press: @escaping (BannerButton) -> Void, entered: @escaping () -> Void, moved: @escaping (String, BannerPlace) -> Void) {
        (self.press, self.entered, self.moved) = (press, entered, moved)
    }

    func show(speed: Double, isPaused: Bool, places: [String: BannerPlace]) {
        let state = view.rootView.state
        if state.speed != speed { state.speed = speed }
        if state.isPaused != isPaused { state.isPaused = isPaused }
        // It stays on its display, also if that has another size now.
        let screen = isShown ? panel.screen : NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }
        guard let screen = screen ?? .main, case let id = screen.id, display != id || view.layout?.screen != screen.visibleFrame
        else { return }
        let layout = BannerLayout(screen: screen.visibleFrame), isNew = !isShown
        display = id
        view.layout = layout
        view.dropped = { [moved] in moved(id, layout.place(of: $0)) }
        panel.setFrame(layout.frame(for: places[id]), display: true)
        guard isNew else { return }
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        panel.animator().alphaValue = 1
    }

    func hide() {
        guard isShown else { return }
        display = nil
        view.leave()
        panel.orderOut(nil)
    }

    func owns(_ window: NSWindow?) -> Bool { isShown && window === panel }

    /// Its origin is at the top left, as in Accessibility.
    var frame: CGRect? {
        guard isShown, let height = NSScreen.screens.first?.frame.height else { return nil }
        return CGRect(origin: CGPoint(x: panel.frame.minX, y: height - panel.frame.maxY), size: panel.frame.size)
    }
}

private extension NSScreen {
    /// The same after a restart, unlike the display's number.
    var id: String {
        cgDirectDisplayID.flatMap { CGDisplayCreateUUIDFromDisplayID($0) }
            .map { CFUUIDCreateString(nil, $0.takeRetainedValue()) as String } ?? localizedName
    }
}

/// Handles every press itself, so that one on a button can still become a drag.
final class BannerView: NSHostingView<BannerCard> {
    var layout: BannerLayout?
    var entered: () -> Void = {}
    var dropped: (CGRect) -> Void = { _ in }
    private var grab: (pointer: CGPoint, frame: CGRect, edge: BannerLayout.Edge?)?
    private var isDragging = false
    private var setsCursor = false
    private var pendingCursor: Task<Void, Never>?
    private var state: BannerState { rootView.state }

    required init(rootView: BannerCard) {
        super.init(rootView: rootView)
        sizingOptions = []
        // The Mac can use another direction than parry's language.
        userInterfaceLayoutDirection = NSApp.userInterfaceLayoutDirection
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }

    /// The button to press or the edge to resize from. The point is measured from the lower left, like the ones of events.
    private func target(at point: CGPoint) -> (button: BannerButton?, edge: BannerLayout.Edge?) {
        // On a small banner, the edges reach over the buttons. The buttons win, also while they're turned off.
        guard let button = state.frames.first(where: { $0.value.contains(CGPoint(x: point.x, y: bounds.height - point.y)) })?.key
        else { return (nil, BannerLayout.edge(at: point, in: bounds.size)) }
        return (state.isEnabled(button) ? button : nil, nil)
    }

    private func hover(_ button: BannerButton?) {
        if state.hovered != button { state.hovered = button }
    }

    override func mouseEntered(with event: NSEvent) {
        entered()
        mouseMoved(with: event)
    }
    override func mouseMoved(with event: NSEvent) {
        hover(target(at: event.locationInWindow).button)
        updateCursor()
    }
    override func mouseExited(with event: NSEvent) {
        hover(nil)
        updateCursor()
    }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        let point = event.locationInWindow, target = target(at: point)
        grab = (window.convertPoint(toScreen: point), window.frame, target.edge)
        state.pressed = target.button
    }

    override func mouseDragged(with event: NSEvent) {
        guard let window, let grab, let layout else { return }
        let pointer = window.convertPoint(toScreen: event.locationInWindow)
        let delta = CGVector(dx: pointer.x - grab.pointer.x, dy: pointer.y - grab.pointer.y)
        // An unsteady hand can slip during a click, so a press only becomes a drag once it leaves its button.
        guard isDragging || hypot(delta.dx, delta.dy) >= 4 && (state.pressed == nil || state.pressed != target(at: event.locationInWindow).button)
        else { return }
        isDragging = true
        state.pressed = nil
        hover(nil)
        window.setFrame(layout.drag(grab.frame, by: delta, from: grab.edge), display: true)
        updateCursor()
    }

    override func mouseUp(with event: NSEvent) {
        mouseDragged(with: event)
        let pressed = state.pressed == target(at: event.locationInWindow).button ? state.pressed : nil
        release()
        updateCursor()
        if let pressed { rootView.press(pressed) }
    }

    /// Keeps the new place, also if the reading ends during a drag.
    private func release() {
        if isDragging, let window { dropped(window.frame) }
        (grab, isDragging, state.pressed) = (nil, false, nil)
    }

    func leave() {
        release()
        hover(nil)
        pendingCursor?.cancel()
        pendingCursor = nil
        releaseCursor()
    }

    // The app in front normally chooses the cursor. If macOS ever drops this private setting, only the cursor is lost.
    private static let setsCursorInBackground: ((Bool) -> Void)? = {
        typealias Connection = @convention(c) () -> Int32
        typealias SetProperty = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32
        guard let quartz = CFBundleGetBundleWithIdentifier("com.apple.CoreGraphics" as CFString),
              let connection = CFBundleGetFunctionPointerForName(quartz, "CGSMainConnectionID" as CFString),
              let setProperty = CFBundleGetFunctionPointerForName(quartz, "CGSSetConnectionProperty" as CFString) else { return nil }
        let id = unsafeBitCast(connection, to: Connection.self)()
        return { _ = unsafeBitCast(setProperty, to: SetProperty.self)(id, id, "SetsCursorInBackground" as CFString, $0 as CFBoolean) }
    }()

    private func releaseCursor() {
        if setsCursor { Self.setsCursorInBackground?(false) }
        setsCursor = false
    }

    /// The app in front can also react to the pointer, so set the cursor a moment later.
    private func updateCursor() {
        guard pendingCursor == nil else { return }
        pendingCursor = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(50))
            guard !Task.isCancelled, let self else { return }
            self.pendingCursor = nil
            guard let window = self.window else { return }
            let pointer = NSEvent.mouseLocation, point = window.convertPoint(fromScreen: pointer)
            guard window.isVisible, self.isDragging || NSWindow.windowNumber(at: pointer, belowWindowWithWindowNumber: 0) == window.windowNumber
            else { return self.releaseCursor() }
            if !self.setsCursor { Self.setsCursorInBackground?(true) }
            self.setsCursor = true
            if let edge = self.isDragging ? self.grab?.edge : self.target(at: point).edge {
                NSCursor.frameResize(position: edge, directions: .all).set()
            } else if self.isDragging {
                NSCursor.closedHand.set()
            } else {
                (self.state.hovered == nil ? NSCursor.openHand : .arrow).set()
            }
        }
    }
}

struct BannerCard: View {
    static let size = CGSize(width: 330, height: 52)
    @ObservedObject var state: BannerState
    let press: (BannerButton) -> Void
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        GeometryReader { area in
            // Sharp at any size, unlike a scaled image
            let scale = min(area.size.width / Self.size.width, area.size.height / Self.size.height)
            let shape = RoundedRectangle(cornerRadius: Self.size.height / 2 * scale)
            controls(scale).frame(width: area.size.width, height: area.size.height)
                .background(Color(nsColor: .windowBackgroundColor), in: shape)
                .overlay { shape.strokeBorder(Color(nsColor: contrast == .increased ? .labelColor : .separatorColor)) }
        }
    }

    private func controls(_ scale: CGFloat) -> some View {
        HStack(spacing: 8 * scale) {
            group {
                button(.previous, "backward.end.fill", "previousSentence", scale)
                button(.playPause, state.isPaused ? "play.fill" : "pause.fill", state.isPaused ? "resume" : "pause", scale)
                button(.next, "forward.end.fill", "nextSentence", scale)
            }
            // As in media players, these point the same way in every language.
            .environment(\.layoutDirection, .leftToRight)
            group {
                button(.slower, "minus", "slower", scale)
                Text(state.speed.formatted(.number.precision(.fractionLength(1))) + "×")
                    .font(.system(size: 13 * scale, weight: .medium)).monospacedDigit()
                    .minimumScaleFactor(0.7).lineLimit(1).frame(width: 44 * scale)
                    .accessibilityLabel(L("speed")).accessibilityValue(state.speed.formatted(.number.precision(.fractionLength(1))) + "×")
                button(.faster, "plus", "faster", scale)
            }
            group { button(.stop, "stop.fill", "stop", scale) }
        }
    }

    private func group(@ViewBuilder _ content: () -> some View) -> some View {
        HStack(spacing: 0, content: content).background(Color(nsColor: .quaternaryLabelColor)).clipShape(.capsule)
            .overlay { if contrast == .increased { Capsule().strokeBorder(.primary) } }
    }

    private func button(_ button: BannerButton, _ symbol: String, _ title: String, _ scale: CGFloat) -> some View {
        Image(systemName: symbol).font(.system(size: 14 * scale, weight: .semibold))
            .foregroundStyle(state.isEnabled(button) ? .primary : .tertiary)
            .frame(width: 40 * scale, height: 36 * scale)
            .background(.primary.opacity(state.pressed == button ? 0.2 : state.hovered == button ? 0.1 : 0), in: .capsule)
            .help(L(title))
            // The view handles the mouse. A real button would also react to it.
            .accessibilityRepresentation { Button(L(title)) { press(button) }.disabled(!state.isEnabled(button)) }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { state.frames[button] = $0 }
    }
}
