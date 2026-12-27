import Carbon.HIToolbox
import AppKit
import AVFoundation
import Combine
import ParryCore
import SwiftUI

enum Trigger { case hover, shortcut, preview }

struct ReadingTarget: Equatable {
    let bundleID: String
    let name: String
    var isRegular = true

    static var frontmost: Self? {
        target(NSWorkspace.shared.frontmostApplication)
    }

    private static func target(_ app: NSRunningApplication?) -> Self? {
        guard #available(macOS 27.3, *), let app, app != .current,
              let id = app.bundleIdentifier, !id.isEmpty else { return nil }
        return Self(bundleID: id, name: app.localizedName ?? id, isRegular: app.activationPolicy == .regular)
    }

    /// Only resolve the window owner after AX denies a hit. A selection in
    /// the front app takes precedence over any window under the pointer.
    @MainActor static func at(_ point: CGPoint) -> Self? {
        guard let height = NSScreen.screens.first?.frame.height else { return nil }
        let location = NSPoint(x: point.x, y: height - point.y)
        let number = NSWindow.windowNumber(at: location, belowWindowWithWindowNumber: 0)
        guard let id = CGWindowID(exactly: number), id != kCGNullWindowID,
              let windows = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]],
              let pid = windows.first?[kCGWindowOwnerPID as String] as? pid_t else { return nil }
        return target(NSRunningApplication(processIdentifier: pid))
    }

    var warning: String { String(format: L("appAccess"), name) }
}

enum ReadingPermission: String {
    case access, screen

    var settingsURL: URL {
        let pane = self == .access ? "Accessibility" : "ScreenCapture"
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_\(pane)")!
    }

    static func checkAccess(to bundleID: String?, prompt: Bool = false) -> Bool {
        var options: [String: Any] = [:]
        if #available(macOS 27.3, *), let bundleID {
            options[kAXTrustedCheckOptionTargetBundleIdentifier as String] = bundleID
        }
        if prompt { options[kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String] = true }
        return AXIsProcessTrustedWithOptions(options as CFDictionary)
    }

    func request(for target: ReadingTarget?) {
        switch self {
        case .access:
            _ = Self.checkAccess(to: target?.bundleID, prompt: true)
        case .screen:
            _ = CGRequestScreenCaptureAccess()
        }
    }
}

extension Scope {
    var captureDetail: CaptureDetail {
        switch self {
        case .word: .words
        case .line: .lines
        case .off: .none
        }
    }
}

extension Preferences {
    func captureDetail(for trigger: Trigger) -> CaptureDetail {
        var detail = scope.captureDetail
        detail.startAtWord = trigger == .shortcut && startReadingFrom == .word
        return detail
    }
}

/// Speech reports UTF-16 positions within its utterance. When only part of
/// the sample is spoken, the marker still uses the full text view's offsets.
func previewRangeInSample(_ range: NSRange, selection: NSRange?) -> NSRange? {
    guard range.location != NSNotFound else { return nil }
    guard let selection, selection.length > 0 else { return range }
    guard range.location <= selection.length, range.length <= selection.length - range.location else { return nil }
    return NSRange(location: selection.location + range.location, length: range.length)
}

/// Schedule work only at a new dwell point. Tiny hand movements should neither
/// delay the dwell forever nor start the same line again.
struct Dwell {
    private var anchor: CGPoint?
    private var lastLine: (rect: CGRect, isSilenced: Bool)?
    private var lastSelection: Int?

    mutating func moved(to point: CGPoint) -> Bool {
        if let lastLine {
            if !lastLine.rect.insetBy(dx: -3, dy: -3).contains(point) { self.lastLine = nil }
            else if !lastLine.isSilenced { return false }
        }
        if let anchor, hypot(anchor.x - point.x, anchor.y - point.y) < 5 { return false }
        anchor = point
        return true
    }

    mutating func resetPosition() {
        anchor = nil
        lastLine = nil
    }

    /// After a click stops a line, only a selection is read there until the pointer leaves.
    mutating func silence(keepingSelection: Bool) {
        anchor = nil
        lastLine?.isSilenced = true
        if !keepingSelection { lastSelection = nil }
    }

    func selectionToSkip(for trigger: Trigger) -> Int? {
        trigger == .hover ? lastSelection : nil
    }

    /// Selections have priority regardless of the pointer's position. Keep a
    /// fingerprint only, so a long selection isn't held after reading ends.
    @discardableResult
    mutating func remember(_ passage: Passage, trigger: Trigger = .hover) -> Bool {
        if trigger == .hover, lastLine?.isSilenced == true {
            guard passage.isSelection else { lastSelection = nil; return false }
        } else {
            lastLine = passage.isSelection ? nil : passage.lines.first.map { ($0.rect, false) }
        }
        let key = passage.isSelection ? passage.text.hashValue : nil
        defer { lastSelection = key }
        return trigger == .shortcut || key == nil || key != lastSelection
    }
}

@MainActor final class Reader: ObservableObject {
    private let store: UserDefaults
    private let checkAccess: (String?) -> Bool
    @Published var preferences: Preferences {
        didSet {
            guard oldValue != preferences else { return }
            preferences.save(to: store)
            if oldValue.hover != preferences.hover || oldValue.delay != preferences.delay { configureHover() }
            if oldValue.providerID != preferences.providerID || oldValue.voices != preferences.voices ||
                oldValue.quality != preferences.quality {
                feedback = nil
                stop()
                speech.releaseUnused(provider: preferences.provider, quality: preferences.quality)
                if oldValue.providerID != preferences.providerID { refreshVoices() }
            }
            if oldValue.speed != preferences.speed { speech.setSpeed(preferences.speed) }
            if oldValue.scope != preferences.scope || oldValue.style != preferences.style ||
                oldValue.opacity != preferences.opacity || oldValue.tint != preferences.tint { highlight.hide() }
        }
    }
    @Published private(set) var hasAnyAccess: Bool
    @Published private var hasFullAccess = false
    @Published private(set) var deniedApp: ReadingTarget?
    var accessWarning: String? { deniedApp?.warning ?? (hasAnyAccess ? nil : L("missing")) }
    @Published private(set) var screen = CGPreflightScreenCaptureAccess()
    @Published private(set) var voices: [SpeechVoice] = []
    @Published private(set) var active: Trigger? {
        didSet { if oldValue != active { updateInteractionMonitors() } }
    }
    @Published private(set) var feedback: String?
    @Published private(set) var recording = false
    @Published private(set) var shortcutError: String?
    @Published private(set) var previewRange: NSRange?
    @Published private(set) var previewVoice: String?
    var onStatusChange: (() -> Void)?
    var showPermissions: (() -> Void)?
    weak var sampleView: SampleText?
    private let hotKey = HotKey()
    private let speech: SpeechEngine
    private var voiceChanges: AnyCancellable?
    private let capture = TextCapture()
    private let highlight = Highlight()
    let notice = Notice()
    private var keyMonitor: Any?
    private var localShortcut: Any?
    private var movementMonitor: Any?
    private var interactionMonitors: [Any] = []
    private var positionValid = true
    private var dwell = Dwell()
    private var pendingHover: Task<Void, Never>?
    private var pendingRead: Task<Void, Never>?
    private var generation = 0

    init(store: UserDefaults = .standard,
         checkAccess: @escaping (String?) -> Bool = { ReadingPermission.checkAccess(to: $0) },
         speech: SpeechEngine? = nil) {
        self.store = store
        self.checkAccess = checkAccess
        self.speech = speech ?? SpeechEngine()
        hasAnyAccess = checkAccess(nil)
        preferences = Preferences.load(from: store)
        refreshAccessScope()
    }

    var shortcutPrompts: some Publisher<String, Never> {
        let starts = $recording.dropFirst().filter { $0 }.map { _ in L("press") }
        let errors = $shortcutError.dropFirst().compactMap { $0 }
        return starts.merge(with: errors)
    }

    // A failed attempt can leave an error in Settings while the previous shortcut works.
    var registeredShortcut: Shortcut? { hotKey.isRegistered ? preferences.shortcut : nil }

    var voice: String {
        get {
            let saved = preferences.voices[preferences.providerID]
            return availableVoice(saved) ?? initialVoice?.id ?? ""
        }
        set { preferences.voices[preferences.providerID] = newValue }
    }

    /// The first Mac voice is the one chosen in System Settings. Without a choice, macOS returns a compact voice
    /// even if a better one is installed for that language and region.
    private var initialVoice: SpeechVoice? {
        guard let first = voices.first, first.id.contains("compact.") else { return voices.first }
        let region = voices.filter { $0.language == first.language }
        return VoiceGroup(id: first.language, title: "", voices: region).upgrade(for: first) ?? first
    }

    /// macOS can replace a Basic voice after its first use, which only changes the size in its ID.
    func availableVoice(_ id: String?) -> String? {
        func key(_ id: String) -> String { id.replacingOccurrences(of: ".super-compact.", with: ".compact.") }
        guard let id else { return nil }
        return (voices.first { $0.id == id } ?? voices.first { key($0.id) == key(id) })?.id
    }

    func start() {
        hotKey.action = { [weak self] in self?.toggle() }
        if !hotKey.register(preferences.shortcut) { shortcutError = L("taken") }
        // App-directed key events can arrive without going through the
        // system hot-key dispatcher. Handle them only inside our own window.
        localShortcut = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let shortcut = self.registeredShortcut,
                  Shortcut(event: event) == shortcut else { return event }
            if !event.isARepeat { self.toggle(local: true) }
            return nil
        }
        configureHover()
        voiceChanges = NotificationCenter.default.publisher(for: AVSpeechSynthesizer.availableVoicesDidChangeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                if self?.preferences.provider == .system { self?.refreshVoices() }
            }
        refreshVoices()
    }

    func relaunch(_ app: URL) async throws {
        finishRecording()
        stop()
        // Release the global shortcut before the replacement tries to register it.
        hotKey.unregister()
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        do {
            _ = try await NSWorkspace.shared.openApplication(at: app, configuration: configuration)
        } catch {
            finishRecording(preferences.shortcut)
            throw error
        }
    }

    func refreshVoices(_ inventory: [SpeechVoice]? = nil) {
        voices = inventory ?? speech.voices(for: preferences.provider)
        if let match = availableVoice(previewVoice), match != previewVoice { previewVoice = match }
    }

    func refreshPermissions() {
        // Opening Settings makes parry frontmost. Recheck the app that failed.
        refreshPermissions(for: deniedApp)
        refreshAccessScope()
    }

    // Only Settings needs to distinguish full access from a list of apps.
    // Keep this check out of the per-target read and hover path.
    private func refreshAccessScope() {
        guard #available(macOS 27.3, *) else { return }
        let full = hasAnyAccess && checkAccess(kAXTrustedCheckTargetAllApplications as String)
        if hasFullAccess != full { hasFullAccess = full }
    }

    private func refreshPermissions(for target: ReadingTarget?) {
        // General trust can mean that just one other app is allowed.
        let trusted = checkAccess(nil)
        let denied = target.flatMap { checkAccess($0.bundleID) ? nil : $0 }
        let captureAllowed = CGPreflightScreenCaptureAccess()
        if screen != captureAllowed { screen = captureAllowed }
        if hasAnyAccess != trusted || deniedApp != denied {
            hasAnyAccess = trusted
            deniedApp = denied
            if !trusted || denied != nil { feedback = nil }
            onStatusChange?()
        }
    }

    func allowed(_ permission: ReadingPermission) -> Bool {
        permission == .access ? hasAnyAccess && deniedApp == nil : screen
    }

    func permissionSteps(_ permission: ReadingPermission) -> String? {
        if permission == .access, #available(macOS 27.3, *) {
            guard hasAnyAccess else { return L("accessSteps") }
            if let app = deniedApp { return String(format: L("appAccessSteps"), app.name) }
            return hasFullAccess ? nil : L("addAppsSteps")
        }
        return allowed(permission) ? nil : L("enableSteps")
    }

    func openPrivacy(_ permission: ReadingPermission) {
        // A request can just add parry to Recently Requested without
        // presenting a prompt. Always take the user to the relevant pane.
        if !allowed(permission) { permission.request(for: deniedApp) }
        NSWorkspace.shared.open(permission.settingsURL)
        refreshPermissions()
    }

    func restoreDefaults() {
        var defaults = Preferences()
        if recording || shortcutError != nil || preferences.shortcut != defaults.shortcut {
            finishRecording(defaults.shortcut)
            // If registration failed, preserve the previous setting and
            // the error shown by finishRecording.
            defaults.shortcut = preferences.shortcut
        }
        feedback = nil
        preferences = defaults
        stop()
    }

    func retryShortcut() {
        guard !recording, !hotKey.isRegistered, shortcutError != nil, hotKey.register(preferences.shortcut) else { return }
        shortcutError = nil
        onStatusChange?()
    }

    func beginRecording() {
        guard !recording else { return }
        recording = true
        shortcutError = nil
        hotKey.unregister()
        stop()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            if event.isARepeat { return nil }
            if event.keyCode == kVK_Escape { self.finishRecording(); return nil }
            guard let value = Shortcut(event: event) else { self.shortcutError = L("invalid"); return nil }
            // Command can change the layout, but not with Caps Lock on. Shift distinguishes Redo from Undo.
            let flags = event.modifierFlags.intersection([.command, .option, .control])
            let items = NSApp.mainMenu?.items.flatMap { $0.submenu?.items ?? [] } ?? []
            let typed = event.characters(byApplyingModifiers: event.modifierFlags.subtracting(.capsLock))
            let key = event.modifierFlags.contains(.shift) ? typed?.uppercased() : typed?.lowercased()
            if items.contains(where: { $0.keyEquivalent == key && $0.keyEquivalentModifierMask == flags }) {
                self.finishRecording()
                self.shortcutError = L("taken")
            } else { self.finishRecording(value) }
            return nil
        }
    }

    func finishRecording(_ shortcut: Shortcut? = nil) {
        guard recording || shortcut != nil else { return }
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        recording = false
        hotKey.unregister()
        if let shortcut, hotKey.register(shortcut) {
            preferences.shortcut = shortcut
            shortcutError = nil
        } else {
            let restored = hotKey.register(preferences.shortcut)
            shortcutError = shortcut == nil && restored ? nil : L("taken")
        }
        onStatusChange?()
    }

    private func configureHover() {
        if let movementMonitor { NSEvent.removeMonitor(movementMonitor) }
        movementMonitor = nil
        resetHover(keepingSelection: true)
        if active == .hover { stop() }
        updateInteractionMonitors()
        guard preferences.hover else { return }
        movementMonitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
            if let point = event.cgEvent?.location { self?.moved(to: point, sample: false) }
        }
    }

    /// The shortcut also needs to notice when a click or scroll makes its
    /// captured rectangles stale. Never monitor movement for shortcut mode.
    private func updateInteractionMonitors() {
        guard preferences.hover || active == .shortcut else {
            interactionMonitors.forEach { NSEvent.removeMonitor($0) }
            interactionMonitors.removeAll()
            return
        }
        guard interactionMonitors.isEmpty else { return }
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
        let external = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            self?.pointerInteraction(event)
        }
        let local = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            // The Settings button must see the active session on mouse-up
            // so that clicking Stop doesn't start another preview.
            self?.pointerInteraction(event, local: true)
            return event
        }
        interactionMonitors = [external, local].compactMap { $0 }
    }

    func pointerInteraction(_ event: NSEvent, local: Bool = false) {
        // Two fingers resting on a trackpad, as for a right-click, send a scroll without any movement.
        if event.type == .scrollWheel, event.scrollingDeltaX == 0, event.scrollingDeltaY == 0 { return }
        pointerInteraction(event.type, local: local)
    }

    func pointerInteraction(_ event: NSEvent.EventType, local: Bool = false) {
        let stops = active == .hover && playing != nil && !(local && event == .leftMouseDown)
        // Scrolling and interacting with our own menu leave the app's selection intact.
        if stops && event != .scrollWheel { dwell.silence(keepingSelection: event != .leftMouseDown) }
        else { resetHover(keepingSelection: local || event == .scrollWheel) }
        cancelLookup()
        if stops { stop() }
        invalidateGeometry()
    }

    func changedApp() {
        resetHover()
        if active == .hover || pendingRead != nil { stop() }
        // A shortcut starts explicit playback. Keep listening while working
        // in another app, without drawing over the newly active window.
        invalidateGeometry()
    }

    private func invalidateGeometry() {
        if (active == .shortcut || active == .hover) && positionValid {
            positionValid = false
            highlight.hide()
        }
    }

    func resetHover(keepingSelection: Bool = false) {
        pendingHover?.cancel()
        pendingHover = nil
        if keepingSelection { dwell.resetPosition() }
        else { dwell = Dwell() }
    }

    func settingsPageChanged() {
        finishRecording()
        // Another app's selection may still be read aloud.
        resetHover(keepingSelection: true)
        if playing == .sample { stop() }
        clearPlaybackFeedback()
    }

    func clearPlaybackFeedback() {
        guard feedback != nil else { return }
        feedback = nil
        onStatusChange?()
    }

    /// The pointer or document moved. Discard outstanding work without
    /// interrupting speech that was already playing during a lookup.
    private func cancelLookup() {
        guard let pendingRead else { return }
        pendingRead.cancel()
        self.pendingRead = nil
        if playing == nil { active = nil; onStatusChange?() }
    }

    func sampleMoved(to point: CGPoint) {
        guard preferences.hover else { return }
        moved(to: point, sample: true)
    }

    private func moved(to point: CGPoint, sample: Bool) {
        guard !recording, active == nil || active == .hover, NSEvent.pressedMouseButtons == 0,
              dwell.moved(to: point) else { return }
        pendingHover?.cancel()
        cancelLookup()
        let delay = preferences.delay
        pendingHover = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard let self, !Task.isCancelled, !self.recording, self.active == nil || self.active == .hover,
                  NSEvent.pressedMouseButtons == 0 else { return }
            // The sample's tracking area cancels this task on exit. Elsewhere,
            // check that the pointer is still where the external event was.
            if sample {
                self.read(at: point, trigger: .hover, local: true)
            } else if !NSApp.isActive, let now = CGEvent(source: nil)?.location,
                      hypot(point.x - now.x, point.y - now.y) < 6 {
                self.read(at: now, trigger: .hover)
            }
        }
    }

    func toggle(at point: CGPoint? = nil, local: Bool = false) {
        // A pending hover lookup must yield to a deliberate shortcut.
        if playing != nil || active == .shortcut { stop(); return }
        guard let point = point ?? CGEvent(source: nil)?.location else { return }
        read(at: point, trigger: .shortcut, local: local)
    }

    private func read(at point: CGPoint, trigger: Trigger, local: Bool = false) {
        if trigger == .shortcut { stop() }
        positionValid = true
        let detail = preferences.captureDetail(for: trigger)
        if local || NSApp.isActive {
            if let passage = sampleView?.passage(at: point, detail: detail) {
                if dwell.remember(passage, trigger: trigger) { play(passage, trigger: trigger, source: .sample) }
            } else if trigger == .shortcut {
                // Away from the text, use Listen's inline marker for the full sample.
                if let sample = sampleView?.passage(at: nil, detail: .none) {
                    play(sample, trigger: .preview, source: .sample)
                } else {
                    feedback = L("empty")
                    notice.show(accessWarning ?? L("empty"))
                    onStatusChange?()
                }
            }
            return
        }
        guard canRead(.frontmost, trigger: trigger) else { return }
        let previous = dwell.selectionToSkip(for: trigger)
        lookup(for: trigger, pointedApp: { ReadingTarget.at(point) }) { [capture, screen] in
            await capture.readResult(at: point, allowOCR: screen, detail: detail, ignoringSelection: previous)
        }
    }

    func canRead(_ target: ReadingTarget?, trigger: Trigger) -> Bool {
        // Keep the original denial while a privacy pane or authentication dialog has focus.
        if trigger == .hover, let deniedApp, deniedApp.bundleID != target?.bundleID {
            guard let target, target.bundleID != "com.apple.systempreferences",
                  target.isRegular || checkAccess(target.bundleID) else { return false }
        }
        refreshPermissions(for: target)
        guard allowed(.access) else {
            if trigger == .shortcut { showPermissions?() }
            return false
        }
        return true
    }

    func lookup(for trigger: Trigger, pointedApp: @escaping () -> ReadingTarget? = { nil },
                fetch: @escaping () async -> CaptureResult) {
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        pendingRead?.cancel()
        // Otherwise text recognition could read it aloud.
        notice.hide()
        if active == nil { active = trigger; onStatusChange?() }
        // Hovering looks for text too often to load the model each time.
        if trigger == .shortcut { speech.prepare(provider: preferences.provider, quality: preferences.quality) }
        pendingRead = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let result = await fetch()
            guard !Task.isCancelled, let self else { return }
            self.pendingRead = nil
            let sameApp = NSWorkspace.shared.frontmostApplication?.processIdentifier == front
            if sameApp, case .found(let passage) = result, self.dwell.remember(passage, trigger: trigger) {
                self.play(passage, trigger: trigger, source: .external)
                return
            }
            if self.playing == nil { self.active = nil }
            // Confirm the window owner is actually denied before naming it.
            if sameApp, case .pointAccessDenied = result, !self.canRead(pointedApp(), trigger: trigger) { return }
            if trigger == .shortcut {
                self.feedback = L("empty")
                if sameApp { self.notice.show(L("empty")) }
            }
            self.onStatusChange?()
        }
    }

    var sample: String {
        let selection = voice
        return sample(for: voices.first(where: { $0.id == selection })?.language ?? "en")
    }

    private func sample(for language: String) -> String {
        let available = Bundle.main.localizations
        let preferred = Bundle.preferredLocalizations(from: available, forPreferences: [language, "en"]).first ?? "en"
        guard let url = Bundle.main.url(forResource: preferred, withExtension: "lproj"),
              let bundle = Bundle(url: url) else { return L("sample") }
        return bundle.localizedString(forKey: "sample", value: L("sample"), table: nil)
    }

    func preview() {
        if active != nil { stop(); return }
        let passage = sampleView?.passage(at: nil, detail: .words) ?? Passage(text: sample)
        let selection = passage.isSelection ? sampleView?.selectedRange() : nil
        play(passage, trigger: .preview, source: .sample, previewSelection: selection)
    }

    func preview(_ option: SpeechVoice) {
        if previewVoice == option.id { stop(); return }
        cancelLookup()
        play(Passage(text: sample(for: option.language)), trigger: .preview, source: .sample, previewVoice: option.id)
    }

    // Both the shortcut and hover can start in Settings or another app.
    private enum PlaybackSource { case sample, external }
    private var playing: PlaybackSource?

    private func play(_ passage: Passage, trigger: Trigger, source: PlaybackSource,
                      previewSelection: NSRange? = nil, previewVoice: String? = nil) {
        generation &+= 1
        pendingHover?.cancel()
        highlight.hide()
        notice.hide()
        active = trigger
        playing = source
        self.previewVoice = previewVoice
        previewRange = nil
        feedback = nil
        onStatusChange?()
        let current = generation
        speech.speak(passage.text, provider: preferences.provider, voice: previewVoice ?? voice, speed: preferences.speed,
                     quality: preferences.quality) {
            [weak self] range in
            // A picker preview can use a different language from the sample on screen.
            guard let self, self.generation == current, previewVoice == nil else { return }
            if trigger == .preview {
                self.previewRange = previewRangeInSample(range, selection: previewSelection)
            } else if self.positionValid, let rect = passage.bounds(for: range, scope: self.preferences.scope) {
                self.highlight.show(rect, with: self.preferences)
            } else { self.highlight.hide() }
        } completion: { [weak self] result in
            guard let self, self.generation == current else { return }
            self.playing = nil
            self.highlight.hide()
            self.previewRange = nil
            self.previewVoice = nil
            switch result {
            case .completed: break
            case .empty: self.feedback = L("empty")
            case .failed: self.feedback = L("failed")
            }
            // Settings shows its own message below the sample.
            if trigger == .shortcut, source == .external, let feedback = self.feedback { self.notice.show(feedback) }
            if self.pendingRead == nil { self.active = nil }
            self.onStatusChange?()
        }
    }

    func stop() {
        generation &+= 1
        pendingRead?.cancel()
        pendingRead = nil
        pendingHover?.cancel()
        speech.stop()
        playing = nil
        highlight.hide()
        notice.hide()
        previewRange = nil
        previewVoice = nil
        active = nil
        onStatusChange?()
    }
}
