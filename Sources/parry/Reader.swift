import Carbon.HIToolbox
import AppKit
import Combine
import ParryCore
import SwiftUI

enum Trigger { case hover, shortcut, preview }

enum ReadingPermission: String {
    case access, screen

    var settingsURL: URL {
        let pane = self == .access ? "Accessibility" : "ScreenCapture"
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_\(pane)")!
    }

    func request() {
        switch self {
        case .access:
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
            _ = AXIsProcessTrustedWithOptions(options as CFDictionary)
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
    private var lastLine: CGRect?
    private var lastSelection: Int?

    mutating func moved(to point: CGPoint) -> Bool {
        if let lastLine {
            if lastLine.insetBy(dx: -3, dy: -3).contains(point) { return false }
            self.lastLine = nil
        }
        if let anchor, hypot(anchor.x - point.x, anchor.y - point.y) < 5 { return false }
        anchor = point
        return true
    }

    mutating func resetPosition() {
        anchor = nil
        lastLine = nil
    }

    /// Selections have priority regardless of the pointer's position. Keep a
    /// fingerprint only, so a long selection isn't held after reading ends.
    @discardableResult
    mutating func remember(_ passage: Passage, trigger: Trigger = .hover) -> Bool {
        lastLine = passage.isSelection ? nil : passage.lines.first?.rect
        let key = passage.isSelection ? passage.text.hashValue : nil
        defer { lastSelection = key }
        return trigger == .shortcut || key == nil || key != lastSelection
    }
}

@MainActor final class Reader: ObservableObject {
    private let store: UserDefaults
    @Published var preferences: Preferences {
        didSet {
            guard oldValue != preferences else { return }
            preferences.save(to: store)
            if oldValue.hover != preferences.hover || oldValue.delay != preferences.delay { configureHover() }
            if oldValue.providerID != preferences.providerID || oldValue.voices != preferences.voices ||
                oldValue.quality != preferences.quality {
                stop()
                if oldValue.providerID != preferences.providerID { refreshVoices() }
            }
            if oldValue.scope != preferences.scope || oldValue.style != preferences.style ||
                oldValue.opacity != preferences.opacity || oldValue.tint != preferences.tint { highlight.hide() }
        }
    }
    @Published private(set) var access = AXIsProcessTrusted()
    @Published private(set) var screen = CGPreflightScreenCaptureAccess()
    @Published private(set) var voices: [SpeechVoice] = []
    @Published private(set) var active: Trigger? {
        didSet { if oldValue != active { updateInteractionMonitors() } }
    }
    @Published private(set) var feedback: String?
    @Published private(set) var recording = false
    @Published private(set) var shortcutError: String?
    @Published private(set) var previewRange: NSRange?
    var onStatusChange: (() -> Void)?
    var showPermissions: (() -> Void)?
    weak var sampleView: SampleText?
    private let hotKey = HotKey()
    private let speech = SpeechEngine()
    private let capture = TextCapture()
    private let highlight = Highlight()
    private var keyMonitor: Any?
    private var localShortcut: Any?
    private var movementMonitor: Any?
    private var interactionMonitors: [Any] = []
    private var positionValid = true
    private var dwell = Dwell()
    private var pendingHover: Task<Void, Never>?
    private var pendingRead: Task<Void, Never>?
    private var generation = 0

    init(store: UserDefaults = .standard) {
        self.store = store
        preferences = Preferences.load(from: store)
    }

    // A failed attempt can leave an error in Settings while the previous shortcut works.
    var registeredShortcut: Shortcut? { hotKey.isRegistered ? preferences.shortcut : nil }

    var voice: String {
        let saved = preferences.voices[preferences.providerID]
        return voices.first(where: { $0.id == saved })?.id ?? voices.first?.id ?? ""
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
        refreshVoices()
    }

    func refreshVoices() {
        voices = speech.voices(for: preferences.provider)
    }

    func refreshPermissions() {
        let trusted = AXIsProcessTrusted()
        let captureAllowed = CGPreflightScreenCaptureAccess()
        if screen != captureAllowed { screen = captureAllowed }
        let clearWarning = trusted && feedback == L("missing")
        if access != trusted || clearWarning {
            access = trusted
            if clearWarning { feedback = nil }
            onStatusChange?()
        }
    }

    func allowed(_ permission: ReadingPermission) -> Bool {
        permission == .access ? access : screen
    }

    func openPrivacy(_ permission: ReadingPermission) {
        // A request can just add parry to Recently Requested without
        // presenting a prompt. Always take the user to the relevant pane.
        if !allowed(permission) { permission.request() }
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
            self.finishRecording(value)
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
            self?.pointerInteraction(event.type)
        }
        let local = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            // The Settings button must see the active session on mouse-up
            // so that clicking Stop doesn't start another preview.
            self?.pointerInteraction(event.type, local: true)
            return event
        }
        interactionMonitors = [external, local].compactMap { $0 }
    }

    func pointerInteraction(_ event: NSEvent.EventType, local: Bool = false) {
        // Scrolling and interacting with our own menu leave the app's selection intact.
        resetHover(keepingSelection: local || event == .scrollWheel)
        cancelLookup()
        if active == .hover && !(local && event == .leftMouseDown) { stop() }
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
        resetHover()
        if playing == .sample { stop() }
        if feedback == L("empty") || feedback == L("failed") {
            feedback = nil
            onStatusChange?()
        }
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
        let detail = preferences.scope.captureDetail
        if local || NSApp.isActive {
            if let passage = sampleView?.passage(at: point, detail: detail) {
                if dwell.remember(passage, trigger: trigger) { play(passage, trigger: trigger, source: .sample) }
            } else if trigger == .shortcut {
                // Away from the text, use Listen's inline marker for the full sample.
                if let sample = sampleView?.passage(at: nil, detail: .none) {
                    play(sample, trigger: .preview, source: .sample)
                } else {
                    feedback = L("empty")
                    onStatusChange?()
                }
            }
            return
        }
        refreshPermissions()
        guard access else {
            if trigger == .shortcut {
                feedback = L("missing")
                onStatusChange?()
                showPermissions?()
            }
            return
        }
        lookup(for: trigger) { [capture, screen] in
            await capture.read(at: point, allowOCR: screen, detail: detail)
        }
    }

    func lookup(for trigger: Trigger, fetch: @escaping () async -> Passage?) {
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        pendingRead?.cancel()
        if active == nil { active = trigger; onStatusChange?() }
        pendingRead = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let passage = await fetch()
            guard !Task.isCancelled, let self else { return }
            self.pendingRead = nil
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == front, let passage,
                  self.dwell.remember(passage, trigger: trigger) else {
                if trigger == .shortcut { self.feedback = L("empty") }
                if self.playing == nil { self.active = nil; self.onStatusChange?() }
                return
            }
            self.play(passage, trigger: trigger, source: .external)
        }
    }

    var sample: String {
        let lang = voices.first(where: { $0.id == voice })?.language ?? "en"
        let available = Bundle.main.localizations
        let preferred = Bundle.preferredLocalizations(from: available, forPreferences: [lang, "en"]).first ?? "en"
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

    // Both the shortcut and hover can start in Settings or another app.
    private enum PlaybackSource { case sample, external }
    private var playing: PlaybackSource?

    private func play(_ passage: Passage, trigger: Trigger, source: PlaybackSource, previewSelection: NSRange? = nil) {
        generation &+= 1
        pendingHover?.cancel()
        highlight.hide()
        active = trigger
        playing = source
        feedback = nil
        onStatusChange?()
        let current = generation
        speech.speak(passage.text, provider: preferences.provider, voice: voice, speed: preferences.speed,
                     quality: preferences.quality) {
            [weak self] range in
            guard let self, self.generation == current else { return }
            if trigger == .preview {
                self.previewRange = previewRangeInSample(range, selection: previewSelection)
            } else if self.positionValid, let rect = passage.bounds(for: range, scope: self.preferences.scope) {
                self.highlight.show(rect, with: self.preferences)
            } else { self.highlight.hide() }
        } completion: { [weak self] success in
            guard let self, self.generation == current else { return }
            self.playing = nil
            self.highlight.hide()
            self.previewRange = nil
            if !success { self.feedback = L("failed") }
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
        previewRange = nil
        active = nil
        onStatusChange?()
    }
}
