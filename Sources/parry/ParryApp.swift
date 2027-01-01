import AppKit
import Combine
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
    var title: String { LocalizedApplication.mark + "parry · " + message }
    /// Shown in the menu bar instead of the parrot
    var symbol: String? { paused ? "pause.fill" : reading ? "waveform" : nil }

    // The mark keeps ⌥⌘R in this order after a text from right to left.
    var toolTip: String { title + (shortcut.map { " · \u{200E}" + $0 } ?? "") }
    var readNow: String { L("readNow") + (shortcut.map { "    \u{200E}" + $0 } ?? "") }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    let reader: Reader
    let navigation = Navigation()
    private lazy var mediaKeys = MediaKeys(reader: reader)
    private let store: UserDefaults
    private var item: NSStatusItem!
    private var shownStatus: MenuStatus?
    private(set) var settings: NSWindow?
    private(set) var onboarding: OnboardingWindow?
    private var previousApp: NSRunningApplication?
    var displays = NSScreen.screens.map(\.frame)
    private var copies: AnyCancellable?
    private var request: Task<Void, Never>?
    static let parrot: NSImage? = {
        let image = Bundle.main.url(forResource: "MenuParrot", withExtension: "svg").flatMap(NSImage.init(contentsOf:))
            ?? NSImage(systemSymbolName: "bird.fill", accessibilityDescription: nil)
        image?.isTemplate = true
        image?.size = NSSize(width: 21, height: 21)
        return image
    }()

    init(reader: Reader? = nil, store: UserDefaults = .standard) {
        self.reader = reader ?? Reader(store: store)
        self.store = store
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Opening another copy replaces the one that runs.
        if let id = Bundle.main.bundleIdentifier, let launched = NSRunningApplication.current.launchDate {
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: id)
            where (app.launchDate ?? .distantFuture) < launched { app.terminate() }
        }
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
        reader.onStatusChange = { [weak self] in
            self?.updateStatus()
            self?.mediaKeys.update()
        }
        reader.showPermissions = { [weak self] in self?.showPermissions() }
        reader.start()
        // Only one copy can have the port, and one that asks too early never gets it. After an update, the older copy still runs.
        copies = NSWorkspace.shared.publisher(for: \.runningApplications)
            .first { $0.allSatisfy { $0 == .current || $0.bundleIdentifier != Bundle.main.bundleIdentifier } }
            .sink { [weak self] _ in NSApp.servicesProvider = self }
        updateStatus()
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(changedApp),
            name: NSWorkspace.didActivateApplicationNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(changedSpace),
            name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        if Self.isQuiet(NSAppleEventManager.shared().currentAppleEvent) { return }
        openFirstWindow()
    }

    func openFirstWindow() {
        if let step = Onboarding.pending(in: store) {
            openOnboarding(at: step)
        } else if reader.hasAnyAccess, store.integer(forKey: "introduced") == 1 {
            // Older versions contained Kokoro and stored `true`. Show those people once what reads now.
            store.set(2, forKey: "introduced")
            openSettings(.reading)
        } else if !reader.hasAnyAccess || reader.shortcutError != nil {
            openSettings(reader.hasAnyAccess ? .general : .permissions)
        }
    }

    /// At login a window would be in the way. For a service it would come between the text and its reading.
    static func isQuiet(_ launch: NSAppleEventDescriptor?) -> Bool {
        let reason = launch?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue
        return [keyAELaunchedAsLogInItem, keyAELaunchedAsServiceItem].contains(reason)
    }

    /// Services → Read with parry
    @objc func readText(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>?) {
        guard let text = pasteboard.string(forType: .string) else { return }
        request?.cancel()
        request = Task {
            // An app that macOS starts for this comes to the front. Give the focus back before looking for the text.
            for _ in 0..<50 where !Task.isCancelled && NSWorkspace.shared.frontmostApplication == .current && NSApp.keyWindow == nil {
                NSWorkspace.shared.menuBarOwningApplication?.activate()
                try? await Task.sleep(for: .milliseconds(20))
            }
            if !Task.isCancelled { reader.read(text) }
        }
    }

    /// The Dock or another display can leave the banner off the screen. A display's brightness can change too, which moves nothing.
    func applicationDidChangeScreenParameters(_ notification: Notification) {
        reader.updateBanner()
        let frames = NSScreen.screens.map(\.frame)
        if frames != displays { reader.changedScreen() }
        displays = frames
    }

    @objc private func changedApp() {
        reader.changedApp()
    }

    /// The same app can be in front on both Spaces.
    @objc func changedSpace() { reader.changedScreen() }

    @discardableResult private func updateStatus() -> MenuStatus {
        let status = MenuStatus(reading: reader.active != nil, paused: reader.isPaused, recording: reader.recording,
                                accessWarning: reader.accessWarning, shortcut: reader.registeredShortcut?.description,
                                feedback: reader.feedback)
        if shownStatus == nil || status.symbol != shownStatus?.symbol {
            item?.button?.image = status.symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) } ?? Self.parrot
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
        // The keyboard can't reach the banner, so these are here whether it's shown or not.
        if reader.canSkip {
            let banner = BannerState()
            banner.speed = reader.speed
            // An open menu takes ⌘ with an arrow key for itself. Some keyboards only have “+” with Shift, so “=” works too.
            for (title, button, key) in [("previousSentence", BannerButton.previous, "["), ("nextSentence", .next, "]"),
                                         ("slower", .slower, "-"), ("faster", .faster, "+"), ("faster", .faster, "=")] {
                let entry = add(L(title), banner.isEnabled(button) ? #selector(press) : nil, key: key)
                entry.representedObject = button
                entry.isHidden = key == "="
                entry.allowsKeyEquivalentWhenHidden = true
            }
            menu.addItem(.separator())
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
    @objc private func press(_ item: NSMenuItem) { (item.representedObject as? BannerButton).map(reader.press) }
    @objc private func toggleHover() { reader.preferences.hover.toggle() }
    @objc private func showShortcutSettings() { openSettings(.general, or: .practice) }
    @objc private func showPermissions() { openSettings(.permissions, or: .access) }
    @objc func showOnboarding() { openOnboarding(at: .voice, userInitiated: true) }
    @objc private func showSettings() { openSettings(navigation.page, userInitiated: true) }
    @objc private func quit() { NSApp.terminate(nil) }
    @objc private func findSettings() {
        NotificationCenter.default.post(name: navigation.findTarget, object: self)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if let step = onboarding?.progress.step ?? Onboarding.pending(in: store) { openOnboarding(at: step) }
        else { openSettings(navigation.page) }
        return false
    }

    /// An open introduction can solve the same problem.
    private func openSettings(_ page: Page, or step: Onboarding.Step) {
        if onboarding == nil { openSettings(page, userInitiated: true) } else { openOnboarding(at: step, userInitiated: true) }
    }

    private func openOnboarding(at step: Onboarding.Step, userInitiated: Bool = false) {
        if onboarding == nil { closeWindow() }
        comeForward(userInitiated)
        let window = onboarding ?? OnboardingWindow(Onboarding(reader: reader, store: store), navigation: navigation, reader: reader)
        window.delegate = self
        window.progress.step = step
        onboarding = window
        show(window, userInitiated)
    }

    /// Settings and the introduction share the sample and the voice picker, so one replaces the other.
    private func closeWindow() {
        // Keep the focus in parry.
        let app = previousApp
        previousApp = nil
        navigation.choosingVoice = false
        (settings ?? onboarding)?.close()
        previousApp = app
    }

    private func comeForward(_ userInitiated: Bool) {
        if let app = NSWorkspace.shared.frontmostApplication, app != .current { previousApp = app }
        // Waiting until the window is ready can leave the keyboard with the previous app.
        if userInitiated { NSApp.activate(ignoringOtherApps: true) }
        reader.refreshPermissions()
    }

    private func show(_ window: NSWindow?, _ userInitiated: Bool) {
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
        // Show the chosen window even if macOS declined activation.
        if userInitiated { window?.orderFrontRegardless() }
    }

    private func openSettings(_ page: Page, userInitiated: Bool = false) {
        if settings == nil { closeWindow() }
        comeForward(userInitiated)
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
        show(settings, userInitiated)
        if opening { findSettings() }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        reader.retryShortcut()
        reader.refreshPermissions()
        if navigation.page == .reading || onboarding != nil { reader.refreshVoices() }
    }
    func windowDidResignKey(_ notification: Notification) { reader.finishRecording() }
    func windowWillClose(_ notification: Notification) {
        reader.settingsPageChanged()
        NSColorPanel.closeIfCreated()
        if NSApp.isActive { previousApp?.activate() }
        previousApp = nil
        settings = nil
        onboarding = nil
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        onboarding?.isQuitting = true
        let installations = [navigation.updates.installation].compactMap { $0 } + reader.installations
        guard !installations.isEmpty else { return .terminateNow }
        // Let the installers detach the disk image, finish any swap already in progress and remove their files.
        for installation in installations { installation.cancel() }
        Task {
            for installation in installations { await installation.value }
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
final class LocalizedApplication: NSApplication {
    nonisolated static let direction: NSUserInterfaceLayoutDirection = {
        let language = Locale.Language(identifier: Bundle.main.preferredLocalizations.first ?? "en")
        return language.characterDirection == .rightToLeft ? .rightToLeft : .leftToRight
    }()
    /// Starts a text on the right in these languages, even when it begins with a name in Latin letters.
    nonisolated static let mark = direction == .rightToLeft ? "\u{200F}" : ""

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
