import AppKit
import SwiftUI

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    private let reader = Reader()
    private let navigation = Navigation()
    private var item: NSStatusItem!
    private var settings: NSWindow?
    private var previousApp: NSRunningApplication?
    private lazy var parrot: NSImage? = {
        let image = Bundle.main.url(forResource: "MenuParrot", withExtension: "svg").flatMap(NSImage.init(contentsOf:))
            ?? NSImage(systemSymbolName: "bird.fill", accessibilityDescription: "parry")
        image?.isTemplate = true
        image?.size = NSSize(width: 21, height: 21)
        return image
    }()

    func applicationDidFinishLaunching(_ notification: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.setAccessibilityLabel("parry")
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        let bar = NSMenu()
        let application = NSMenu()
        application.addItem(withTitle: L("quit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        bar.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = application
        let edit = NSMenu()
        for (key, action) in [("a", #selector(NSText.selectAll(_:))), ("x", #selector(NSText.cut(_:))),
                              ("c", #selector(NSText.copy(_:))), ("v", #selector(NSText.paste(_:))),
                              ("z", Selector(("undo:"))), ("Z", Selector(("redo:"))),
                              ("f", #selector(findSettings)), ("w", #selector(NSWindow.performClose(_:)))] {
            // These are responder-chain shortcuts, not commands to list in VoiceOver.
            let shortcut = edit.addItem(withTitle: key, action: action, keyEquivalent: key)
            shortcut.isHidden = true
            shortcut.allowsKeyEquivalentWhenHidden = true
        }
        bar.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = edit
        NSApp.mainMenu = bar
        reader.onStatusChange = { [weak self] in self?.updateStatus() }
        reader.showPermissions = { [weak self] in self?.openSettings(.permissions) }
        reader.start()
        updateStatus()
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(changedApp),
            name: NSWorkspace.didActivateApplicationNotification, object: nil)
        if !reader.access || reader.shortcutError != nil || !UserDefaults.standard.bool(forKey: "introduced") {
            openSettings(reader.access ? .general : .permissions)
            UserDefaults.standard.set(true, forKey: "introduced")
        }
    }

    @objc private func changedApp() {
        reader.changedApp()
    }

    private func updateStatus() {
        item.button?.image = reader.active == nil ? parrot : NSImage(systemSymbolName: "waveform", accessibilityDescription: L("reading"))
        item.button?.toolTip = reader.feedback ?? (reader.active == nil ? "parry · " + reader.preferences.shortcut.description : L("reading"))
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        reader.resetHover(keepingSelection: true)
        menu.removeAllItems()
        func add(_ title: String, _ action: Selector?, key: String = "") -> NSMenuItem {
            let entry = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
            entry.target = self
            return entry
        }
        let status = reader.active == nil ? (reader.feedback ?? L("ready")) : L("reading")
        _ = add("parry · " + status, nil)
        menu.addItem(.separator())
        if reader.active == nil {
            _ = add(L("readNow") + "    " + reader.preferences.shortcut.description, #selector(toggle))
        } else {
            _ = add(L("stop"), #selector(stopReading))
        }
        add(L("hover"), #selector(toggleHover)).state = reader.preferences.hover ? .on : .off
        menu.addItem(.separator())
        _ = add(L("settings"), #selector(showSettings), key: ",")
        _ = add(L("quit"), #selector(quit), key: "q")
    }

    @objc private func toggle() {
        DispatchQueue.main.async { self.reader.toggle() }
    }
    @objc private func stopReading() { reader.stop() }
    @objc private func toggleHover() { reader.preferences.hover.toggle() }
    @objc private func showSettings() { openSettings(navigation.page) }
    @objc private func quit() { NSApp.terminate(nil) }
    @objc private func findSettings() {
        NotificationCenter.default.post(name: .findSettings, object: self)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openSettings(navigation.page)
        return false
    }

    private func openSettings(_ page: Page) {
        if !NSApp.isActive { previousApp = NSWorkspace.shared.frontmostApplication }
        reader.refreshPermissions()
        navigation.query = ""
        navigation.page = page
        if settings == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 510),
                                  styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                                  backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.delegate = self
            let host = NSHostingController(rootView: Settings(reader: reader, navigation: navigation))
            host.sceneBridgingOptions = [.title, .toolbars]
            window.contentViewController = host
            window.setContentSize(NSSize(width: 820, height: 510))
            window.center()
            window.setFrameAutosaveName("parrySettings")
            settings = window
        }
        NSApp.activate()
        settings?.makeKeyAndOrderFront(nil)
    }

    func windowDidBecomeKey(_ notification: Notification) { reader.refreshPermissions() }
    func windowDidResignKey(_ notification: Notification) { reader.finishRecording() }
    func windowWillClose(_ notification: Notification) {
        reader.finishRecording()
        reader.stop()
        NSColorPanel.closeIfCreated()
        if NSApp.isActive { previousApp?.activate() }
        previousApp = nil
        settings = nil
    }
    func applicationWillTerminate(_ notification: Notification) { reader.stop() }
}

extension NSColorPanel {
    static func closeIfCreated() {
        if sharedColorPanelExists { shared.close() }
    }
}

// AppKit can otherwise inherit the system's layout when parry alone uses
// Arabic, Hebrew, Persian or Urdu. Use the actual bundle language throughout.
private final class LocalizedApplication: NSApplication {
    nonisolated static let direction: NSUserInterfaceLayoutDirection = {
        let language = Locale.Language(identifier: Bundle.main.preferredLocalizations.first ?? "en")
        return language.characterDirection == .rightToLeft ? .rightToLeft : .leftToRight
    }()

    nonisolated override var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection { Self.direction }
}

@main enum ParryApp {
    @MainActor static func main() {
        let app = LocalizedApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
