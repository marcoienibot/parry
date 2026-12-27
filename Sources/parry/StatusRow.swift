import AppKit

/// The top of the menu: what parry is doing, and the buttons for it in a gray capsule.
final class StatusRow: NSStackView {
    init(_ message: String, shortcut: String?, buttons: [MenuButton]) {
        super.init(frame: .zero)
        let label = NSTextField(labelWithString: message), keys = NSTextField(labelWithString: shortcut ?? "")
        label.textColor = .secondaryLabelColor
        // The menu item already has this name.
        label.cell?.setAccessibilityElement(false)
        keys.textColor = .tertiaryLabelColor
        keys.isHidden = shortcut == nil
        let capsule = Capsule(views: buttons)
        capsule.spacing = 1
        capsule.setHuggingPriority(.required, for: .horizontal)
        capsule.heightAnchor.constraint(equalToConstant: 26).isActive = true
        setViews([label], in: .leading)
        setViews([keys, capsule], in: .trailing)
        // The Mac can use another direction than parry's language.
        for view in [self, capsule] { view.userInterfaceLayoutDirection = NSApp.userInterfaceLayoutDirection }
        edgeInsets = NSEdgeInsets(top: 0, left: 16, bottom: 0, right: 16)
        autoresizingMask = .width
        setFrameSize(NSSize(width: fittingSize.width, height: 34))
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

private final class Capsule: NSStackView {
    // Like a menu item, a button is highlighted as soon as the pointer is over it, also while another app is active.
    override func mouseEntered(with event: NSEvent) { needsDisplay = true }
    override func mouseExited(with event: NSEvent) { needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        let outline = NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2)
        NSColor.quaternaryLabelColor.setFill()
        outline.fill()
        outline.addClip()
        let pointer = window.map { convert($0.mouseLocationOutsideOfEventStream, from: nil) }
        for button in subviews {
            if let pointer, button.frame.contains(pointer) { button.frame.fill(using: .sourceOver) }
            // The line between two buttons
            if button.frame.minX > 0 { NSRect(x: button.frame.minX - 1, y: bounds.midY - 7, width: 1, height: 14).fill(using: .sourceOver) }
        }
    }
}

/// Does what a hidden menu item does. The item gives it a shortcut, as the arrow keys can't reach a button in a menu.
final class MenuButton: NSButton {
    convenience init(_ symbol: String, for item: NSMenuItem) {
        self.init(image: NSImage(systemSymbolName: symbol, accessibilityDescription: item.title) ?? NSImage(),
                  target: item.target, action: item.action)
        toolTip = "\(item.title) (⌘\(item.keyEquivalent.uppercased()))"
        isBordered = false
        symbolConfiguration = .init(pointSize: 12, weight: .semibold)
        widthAnchor.constraint(equalToConstant: 26).isActive = true
        heightAnchor.constraint(equalToConstant: 26).isActive = true
    }

    // The symbol would shift the edges otherwise.
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }

    override func viewDidMoveToSuperview() {
        guard let superview else { return }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect,
                                                              .enabledDuringMouseDrag], owner: superview))
    }

    // A press on the parrot can end here, without a mouse-down in the button.
    override func mouseUp(with event: NSEvent) {
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        // Let the menu handle the release first.
        perform(#selector(performClick), with: nil, afterDelay: 0, inModes: [.eventTracking, .default])
    }

    override func sendAction(_ action: Selector?, to target: Any?) -> Bool {
        enclosingMenuItem?.menu?.cancelTracking()
        return super.sendAction(action, to: target)
    }
}
