import AppKit
import SwiftUI

struct MenuStatus {
    let reading: Bool
    var paused = false
    let recording: Bool
    let accessWarning: String?
    let shortcut: String?
    let feedback: String?

    var shortcutUnavailable: Bool { !reading && !recording && shortcut == nil }
    var needsAccess: Bool { !reading && !recording && shortcut != nil && accessWarning != nil }

    var message: String {
        if paused { L("paused") }
        else if reading { L("reading") }
        else if recording { L("press") }
        else if shortcutUnavailable { L("taken") }
        else { accessWarning ?? feedback ?? L("ready") }
    }
    var title: String { "parry · " + message }
    /// Shown in the menu bar instead of the parrot
    var symbol: String? { paused ? "pause.fill" : reading ? "waveform" : nil }

    var toolTip: String { title + (shortcut.map { " · " + $0 } ?? "") }
    var readNow: String { L("readNow") + (shortcut.map { "    " + $0 } ?? "") }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    let reader: Reader
    private let navigation = Navigation()
    private var item: NSStatusItem!
    private var shownStatus: MenuStatus?
    private var settings: NSWindow?
    private var previousApp: NSRunningApplication?
    private lazy var parrot: NSImage? = {
        let image = Bundle.main.url(forResource: "MenuParrot", withExtension: "svg").flatMap(NSImage.init(contentsOf:))
            ?? NSImage(systemSymbolName: "bird.fill", accessibilityDescription: nil)
        image?.isTemplate = true
        image?.size = NSSize(width: 21, height: 21)
        return image
    }()

    init(reader: Reader? = nil) { self.reader = reader ?? Reader() }

    func applicationDidFinishLaunching(_ notification: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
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
        reader.showPermissions = { [weak self] in self?.showPermissions() }
        reader.start()
        updateStatus()
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(changedApp),
            name: NSWorkspace.didActivateApplicationNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(changedSpace),
            name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        if !reader.hasAnyAccess || reader.shortcutError != nil || !UserDefaults.standard.bool(forKey: "introduced") {
            openSettings(reader.hasAnyAccess ? .general : .permissions)
            UserDefaults.standard.set(true, forKey: "introduced")
        }
    }

    /// The Dock or another display can leave the banner off the screen.
    func applicationDidChangeScreenParameters(_ notification: Notification) { reader.updateBanner() }

    @objc private func changedApp() {
        reader.changedApp()
    }

    /// While paused, nothing else notices.
    @objc private func changedSpace() {
        if reader.isPaused { reader.changedApp() }
    }

    @discardableResult private func updateStatus() -> MenuStatus {
        let status = MenuStatus(reading: reader.active != nil, paused: reader.isPaused, recording: reader.recording,
                                accessWarning: reader.accessWarning, shortcut: reader.registeredShortcut?.description,
                                feedback: reader.feedback)
        if shownStatus == nil || status.symbol != shownStatus?.symbol {
            item?.button?.image = status.symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) } ?? parrot
        }
        if status.toolTip != shownStatus?.toolTip {
            item?.button?.toolTip = status.toolTip
            // Without explicit help, VoiceOver repeats the label as part of the tooltip.
            item?.button?.setAccessibilityHelp(status.shortcut ?? "")
        }
        if status.title != shownStatus?.title { item?.button?.setAccessibilityLabel(status.title) }
        shownStatus = status
        return status
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        reader.resetHover(keepingSelection: true)
        reader.refreshPermissions()
        let status = updateStatus()
        menu.removeAllItems()
        func add(_ title: String, _ action: Selector?, key: String = "") -> NSMenuItem {
            let entry = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
            entry.target = self
            return entry
        }
        func button(_ symbol: String, _ title: String, _ action: Selector, key: String) -> MenuButton {
            let shortcut = add(L(title), action, key: key)
            shortcut.isHidden = true
            shortcut.allowsKeyEquivalentWhenHidden = true
            return MenuButton(symbol, for: shortcut)
        }
        if status.shortcutUnavailable || status.needsAccess {
            _ = add(status.title, status.needsAccess ? #selector(showPermissions) : #selector(showShortcutSettings))
            menu.addItem(.separator())
            _ = add(status.readNow, #selector(toggle))
        } else {
            let row = add(status.message, nil)
            var buttons = [MenuButton]()
            if !status.reading { buttons.append(button("play.fill", "readNow", #selector(toggle), key: "p")) }
            else if status.paused { buttons.append(button("play.fill", "resume", #selector(togglePause), key: "p")) }
            else if reader.canPause { buttons.append(button("pause.fill", "pause", #selector(togglePause), key: "p")) }
            if status.reading { buttons.append(button("stop.fill", "stop", #selector(stopReading), key: "s")) }
            row.view = StatusRow(status.message, shortcut: status.message == L("ready") ? status.shortcut : nil, buttons: buttons)
        }
        add(L("hover"), #selector(toggleHover)).state = reader.preferences.hover ? .on : .off
        menu.addItem(.separator())
        _ = add(L("settings"), #selector(showSettings), key: ",")
        _ = add(L("quit"), #selector(quit), key: "q")
    }

    @objc private func toggle() {
        // Until the menu has closed, it has the keyboard focus instead of the text to read.
        perform(#selector(readSelection), with: nil, afterDelay: 0)
    }
    /// Opening the menu moves the pointer off the text to read.
    @objc private func readSelection() { reader.toggle(at: nil) }
    @objc private func togglePause() { reader.togglePause() }
    @objc private func stopReading() { reader.stop() }
    @objc private func toggleHover() { reader.preferences.hover.toggle() }
    @objc private func showShortcutSettings() { openSettings(.general, userInitiated: true) }
    @objc private func showPermissions() { openSettings(.permissions, userInitiated: true) }
    @objc private func showSettings() { openSettings(navigation.page, userInitiated: true) }
    @objc private func quit() { NSApp.terminate(nil) }
    @objc private func findSettings() {
        NotificationCenter.default.post(name: navigation.findTarget, object: self)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openSettings(navigation.page)
        return false
    }

    private func openSettings(_ page: Page, userInitiated: Bool = false) {
        if let app = NSWorkspace.shared.frontmostApplication, app != .current { previousApp = app }
        // Waiting until the window is ready can leave the keyboard with the previous app.
        if userInitiated { NSApp.activate(ignoringOtherApps: true) }
        reader.refreshPermissions()
        navigation.query = ""
        navigation.page = page
        let opening = settings == nil
        if opening {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 510),
                                  styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                                  backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.collectionBehavior.insert(.moveToActiveSpace)
            window.delegate = self
            let host = NSHostingController(rootView: Settings(reader: reader, navigation: navigation))
            host.sceneBridgingOptions = [.title, .toolbars]
            window.contentViewController = host
            window.setContentSize(NSSize(width: 820, height: 510))
            window.center()
            window.setFrameAutosaveName("parrySettings")
            settings = window
        }
        settings?.makeKeyAndOrderFront(nil)
        NSApp.activate()
        // Show the chosen window even if macOS declined activation.
        if userInitiated { settings?.orderFrontRegardless() }
        if opening { findSettings() }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        reader.retryShortcut()
        reader.refreshPermissions()
        if navigation.page == .voice, reader.preferences.provider == .system { reader.refreshVoices() }
    }
    func windowDidResignKey(_ notification: Notification) { reader.finishRecording() }
    func windowWillClose(_ notification: Notification) {
        reader.settingsPageChanged()
        NSColorPanel.closeIfCreated()
        if NSApp.isActive { previousApp?.activate() }
        previousApp = nil
        settings = nil
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let installation = navigation.updates.installation else { return .terminateNow }
        // Let the installer detach the disk image and finish any swap already in progress.
        installation.cancel()
        Task {
            await installation.value
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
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
