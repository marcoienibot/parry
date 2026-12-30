import Carbon.HIToolbox
import AppKit
import AVFoundation
import Combine
import MediaPlayer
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
        TextCapture.windowOwner(at: point).flatMap { target(NSRunningApplication(processIdentifier: $0.pid)) }
    }

    var warning: String { String(format: L("appAccess"), name) }
}

enum ReadingPermission: String {
    case access, screen

    var settingsURL: URL {
        let pane = self == .access ? "Accessibility" : "ScreenCapture"
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_\(pane)")!
    }

    func request(for target: ReadingTarget?) {
        switch self {
        case .access:
            _ = TextCapture.checkAccess(to: target?.bundleID, prompt: true)
        case .screen:
            _ = CGRequestScreenCaptureAccess()
        }
    }
}

extension Scope {
    var captureDetail: CaptureDetail { self == .word ? .words : .lines }
}

extension Preferences {
    var captureDetail: CaptureDetail {
        var detail = scope.captureDetail
        detail.startAtWord = startReadingFrom == .word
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

    /// The same where the banner was
    mutating func silence(_ rect: CGRect) { lastLine = (rect, true) }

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
        let key = passage.selectionHash
        defer { lastSelection = key }
        return trigger == .shortcut || key == nil || key != lastSelection
    }
}

@MainActor final class Reader: ObservableObject {
    private let store: UserDefaults
    private let checkAccess: (String?) -> Bool
    private let pressedMouseButtons: @MainActor () -> Int
    private let pointer: @MainActor () -> CGPoint?
    @Published var preferences: Preferences {
        didSet {
            guard oldValue != preferences else { return }
            preferences.save(to: store)
            if oldValue.hover != preferences.hover || oldValue.delay != preferences.delay { configureHover() }
            if oldValue.providerID != preferences.providerID || oldValue.voices != preferences.voices ||
                oldValue.quality != preferences.quality {
                feedback = nil
                stop()
                speech.releaseUnused(provider: provider, quality: preferences.quality)
                if oldValue.providerID != preferences.providerID || oldValue.quality != preferences.quality { refreshVoices() }
            }
            if oldValue.speed != preferences.speed { setSpeed(preferences.speed) }
            if oldValue.banner != preferences.banner { updateBanner() }
            if oldValue.scope != preferences.scope || oldValue.style != preferences.style ||
                oldValue.effectiveOpacity != preferences.effectiveOpacity || oldValue.tint != preferences.tint { mark() }
            if oldValue.scope == .off, preferences.scope != .off, let marked { askForPositions(of: marked.passage, isHover: active == .hover) }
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
    private let kokoroData: [KokoroQuality: KokoroData]
    private var voiceChanges: AnyCancellable?
    private var absences: AnyCancellable?
    private let capture = TextCapture()
    private let highlight = Highlight()
    let notice = Notice()
    private(set) lazy var banner = Banner(
        press: { [weak self] in self?.press($0) },
        entered: { [weak self] in
            // On the way to the controls, the pointer chooses no text.
            self?.pendingHover?.cancel()
            self?.cancelLookup()
        },
        moved: { [weak self] in
            self?.preferences.bannerPlaces[$0] = $1
            // The banner may have covered the word.
            self?.mark()
        })
    /// The speed of this reading. The banner doesn't change the one in Settings.
    private(set) var speed = 1.0
    /// Whether another app's text is read aloud, also while paused.
    private var isAloud = false { didSet { updateBanner() } }
    private var keyMonitor: Any?
    private var localShortcut: Any?
    private var movementMonitor: Any?
    private var interactionMonitors: [Any] = []
    /// The passage being read and the range spoken last, or nil if the highlight can't follow it.
    private(set) var marked: (passage: Passage, finder: PositionFinder, range: NSRange?)? { didSet { mark() } }
    private var pendingMark: Task<Void, Never>?
    /// Ends when there's another word to look for.
    private var pause: Task<Void, Never>?
    /// When the last look for a word began, or when the text should have stopped moving after a scroll.
    private var steady = ContinuousClock.now
    /// Someone who reads along touches nothing, so macOS would turn the display off.
    private var displayActivity: NSObjectProtocol?
    private var dwell = Dwell()
    lazy var requestPositions: @Sendable (Passage) async -> Void = { [capture] in await capture.requestPositions(of: $0) }
    private var pendingHover: Task<Void, Never>?
    private var pendingRead: Task<Void, Never>?
    private var generation = 0
    /// Someone who knows parry probably gave it access before. An update can end that, but the old entry stays in System Settings and blocks a new one.
    private let lostAccess: Bool

    init(store: UserDefaults = .standard,
         checkAccess: @escaping (String?) -> Bool = { TextCapture.checkAccess(to: $0) },
         pressedMouseButtons: @escaping @MainActor () -> Int = { NSEvent.pressedMouseButtons },
         pointer: @escaping @MainActor () -> CGPoint? = { CGEvent(source: nil)?.location },
         speech: SpeechEngine? = nil) {
        self.store = store
        self.checkAccess = checkAccess
        self.pressedMouseButtons = pressedMouseButtons
        self.pointer = pointer
        let engine = speech ?? SpeechEngine()
        self.speech = engine
        kokoroData = Dictionary(uniqueKeysWithValues: KokoroQuality.allCases.map {
            ($0, KokoroData(files: engine.files, quality: $0))
        })
        hasAnyAccess = checkAccess(nil)
        lostAccess = store.bool(forKey: "introduced") && !checkAccess(nil)
        preferences = Preferences.load(from: store)
        // Versions that contained Kokoro stored `true` and started with Heart in every language.
        // People who never changed that may read English, so she stays. It stays 1 while access is missing, so look once.
        if store.integer(forKey: "introduced") == 1, !store.bool(forKey: "keptHeart") {
            store.set(true, forKey: "keptHeart")
            if preferences.provider == .kokoro, preferences.voices["kokoro"] == nil {
                preferences.voices["kokoro"] = "3"
                preferences.save(to: store)
            }
        }
        refreshAccessScope()
        for (quality, data) in kokoroData {
            data.onInstall = { [weak self] in self?.installedKokoro(quality) }
        }
    }

    /// Kokoro's data for the chosen quality
    var kokoro: KokoroData { kokoroData[preferences.quality]! }

    /// What reads now. Until its data is on this Mac, Kokoro leaves that to a Mac voice.
    var provider: SpeechProvider { preferences.provider == .kokoro && kokoro.isInstalled ? .kokoro : .system }

    private func installedKokoro(_ quality: KokoroQuality) {
        guard provider == .kokoro, preferences.quality == quality else { return }
        // The sample may change its language. Another app's text goes on with its voice.
        if playing == .sample { stop() }
        refreshVoices()
    }

    func removeKokoro() {
        stop()
        speech.releaseUnused(provider: .system, quality: preferences.quality)
        kokoro.remove()
        refreshVoices()
    }

    var installations: [Task<Void, Never>] { kokoroData.values.compactMap(\.installation) }

    var shortcutPrompts: some Publisher<String, Never> {
        let starts = $recording.dropFirst().filter { $0 }.map { _ in L("press") }
        let errors = $shortcutError.dropFirst().compactMap { $0 }
        return starts.merge(with: errors)
    }

    // A failed attempt can leave an error in Settings while the previous shortcut works.
    var registeredShortcut: Shortcut? { hotKey.isRegistered ? preferences.shortcut : nil }

    var voice: String {
        get {
            let saved = preferences.voices[provider.rawValue]
            return availableVoice(saved) ?? initialVoice(in: voices)?.id ?? ""
        }
        set {
            var saved = preferences.voices
            // Each language keeps the last voice chosen for it. Older settings only have the one that this one replaces.
            for id in [saved[provider.rawValue], newValue].compactMap({ availableVoice($0) }) {
                guard let language = voices.first(where: { $0.id == id })?.language else { continue }
                saved[provider.rawValue + "-" + SpeechLanguage.code(language)] = id
            }
            saved[provider.rawValue] = newValue
            preferences.voices = saved
        }
    }

    /// The first Mac voice is the one chosen in System Settings. Without a choice, macOS returns a compact voice
    /// even if a better one is installed for that language and region.
    private func initialVoice(in voices: [SpeechVoice]) -> SpeechVoice? {
        guard let first = voices.first, first.id.contains("compact.") else { return voices.first }
        let region = voices.filter { $0.language == first.language }
        return VoiceGroup(id: first.language, title: "", voices: region).upgrade(for: first) ?? first
    }

    /// macOS can replace a Basic voice after its first use, which only changes the size in its ID.
    func availableVoice(_ id: String?, in options: [SpeechVoice]? = nil) -> String? {
        func key(_ id: String) -> String { id.replacingOccurrences(of: ".super-compact.", with: ".compact.") }
        guard let id else { return nil }
        let voices = options ?? voices
        return (voices.first { $0.id == id } ?? voices.first { key($0.id) == key(id) })?.id
    }

    /// The first text takes a moment, so never look on the main actor.
    private func otherLanguage(in result: CaptureResult) async -> String? {
        let voice = voice
        guard case .found(let passage) = result, let spoken = voices.first(where: { $0.id == voice })?.language else { return nil }
        return await Task.detached { SpeechLanguage.other(than: spoken, in: passage.text, isSelection: passage.isSelection) }.value
    }

    /// The installed ones while Kokoro reads, kept until they change
    private var macVoices: [SpeechVoice]?

    /// The voice for one text in another language: the last one chosen for that language, or else the one that parry
    /// would start with. A Mac voice takes over from Kokoro if only that speaks the language.
    private func otherVoice(for language: String) -> (provider: SpeechProvider, id: String)? {
        let code = SpeechLanguage.code(language)
        // The Mac's languages also tell the region.
        let region = Locale.preferredLanguages.first { SpeechLanguage.code($0) == code } ?? language
        for provider in provider == .kokoro ? [.kokoro, .system] : [SpeechProvider.system] {
            let all = speech.voices(for: provider, startingWith: region, among: self.provider == .system ? voices : macVoices)
            if provider == .system { macVoices = all }
            let options = all.filter { SpeechLanguage.code($0.language) == code }
            let chosen = [provider.rawValue, provider.rawValue + "-" + code].lazy.compactMap { self.availableVoice(self.preferences.voices[$0], in: options) }
            if let id = chosen.first ?? initialVoice(in: options.filter { !$0.isNovelty })?.id { return (provider, id) }
        }
        return nil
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
        // A locked screen or a dark display isn't an absence. Some people listen that way.
        let workspace = NSWorkspace.shared.notificationCenter
        absences = workspace.publisher(for: NSWorkspace.willSleepNotification)
            .merge(with: workspace.publisher(for: NSWorkspace.sessionDidResignActiveNotification))
            .sink { [weak self] _ in self?.pauseForAbsence() }
        configureHover()
        voiceChanges = NotificationCenter.default.publisher(for: AVSpeechSynthesizer.availableVoicesDidChangeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.macVoices = nil
                if self?.provider == .system { self?.refreshVoices() }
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
        // While Kokoro is missing, a Mac voice for the same language takes over from its voice.
        let kokoro = speech.voices(for: .kokoro)
        let missing = kokoro.first { $0.id == preferences.voices[preferences.providerID] } ?? kokoro[0]
        voices = inventory ?? (provider == .kokoro ? kokoro
            : speech.voices(for: .system, startingWith: preferences.provider == .kokoro ? missing.language : nil))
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
        let first = lostAccess ? L("oldEntry") + "\n" : ""
        if permission == .access, #available(macOS 27.3, *) {
            guard hasAnyAccess else { return first + L("accessSteps") }
            if let app = deniedApp { return String(format: L("appAccessSteps"), app.name) }
            return hasFullAccess ? nil : L("addAppsSteps")
        }
        return allowed(permission) ? nil : first + L("enableSteps")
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
            // The parrot's menu only has these while it's open. Many layouts have letters on the keys of the last four.
            if flags == .command && ["p", "s", "[", "]", "-", "="].contains(key) ||
                items.contains(where: { $0.keyEquivalent == key && $0.keyEquivalentModifierMask == flags }) {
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

    /// The shortcut also needs to notice when a click or scroll moves or covers
    /// the marked word. Never monitor movement for shortcut mode.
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
        // Nothing moves under the banner.
        if banner.owns(event.window) { return }
        pointerInteraction(event.type, local: local)
    }

    func pointerInteraction(_ event: NSEvent.EventType, local: Bool = false) {
        let stops = active == .hover && playing != nil && !(local && event == .leftMouseDown)
        // Scrolling and interacting with our own menu leave the app's selection intact.
        if stops && event != .scrollWheel { dwell.silence(keepingSelection: event != .leftMouseDown) }
        else { resetHover(keepingSelection: local || event == .scrollWheel) }
        cancelLookup()
        if stops { stop() }
        // Opening our menu moves nothing.
        if !local || NSApp.isActive { moveHighlight() }
    }

    /// Another Space or another arrangement of the displays. What was under the pointer or the marker is somewhere else now.
    /// Someone asked for the shortcut's reading, so let it start.
    func changedScreen() {
        resetHover(keepingSelection: true)
        if active == .hover { cancelLookup() }
        moveHighlight()
    }

    func changedApp() {
        resetHover()
        if active == .hover || pendingRead != nil { stop() }
        // A shortcut starts explicit playback. Keep listening while working
        // in another app, without drawing over the newly active window.
        moveHighlight()
    }

    /// Nothing may start to speak once the Mac wakes up or its user comes back.
    private func pauseForAbsence() {
        pendingHover?.cancel()
        cancelLookup()
        if !isPaused { togglePause() }
    }

    /// The word may be somewhere else now, or behind another window. Look for it once things settle.
    private func moveHighlight() {
        highlight.hide()
        steady = .now + .milliseconds(200)
        pendingMark?.cancel()
        pendingMark = nil
        // Nothing can tell where text from an image went.
        if marked?.passage.sources.isEmpty == true { marked = nil } else { mark() }
    }

    private func keepDisplayOn(_ isNeeded: Bool) {
        guard isNeeded != (displayActivity != nil) else { return }
        displayActivity.map(ProcessInfo.processInfo.endActivity)
        displayActivity = isNeeded ? ProcessInfo.processInfo.beginActivity(options: .idleDisplaySleepDisabled, reason: "Reading aloud") : nil
    }

    private func mark() {
        pause?.cancel()
        guard let marked, let range = marked.range, preferences.scope != .off else {
            pendingMark?.cancel()
            pendingMark = nil
            keepDisplayOn(false)
            return highlight.hide()
        }
        guard !marked.passage.sources.isEmpty else { return show(marked.passage.bounds(for: range, scope: preferences.scope)) }
        // Also late in a pause, the first answer can be missing.
        steady = max(steady, .now)
        // Look for one word at a time, and then for the latest one. A slow app can't answer for every word.
        guard pendingMark == nil else { return }
        pendingMark = Task { [weak self, steady] in
            var moved = steady
            try? await Task.sleep(until: steady, clock: .continuous)
            while !Task.isCancelled, let self, let (_, finder, range) = self.marked, let range {
                // A dragged window or scroll bar moves the text until the button is up.
                guard self.pressedMouseButtons() == 0 else {
                    try? await Task.sleep(for: .milliseconds(50))
                    moved = .now
                    continue
                }
                let scope = self.preferences.scope
                let rect = await finder.position(of: range, wholeLine: scope == .line, moved: moved, following: { self.wordToFollow })
                guard !Task.isCancelled else { return }
                guard self.preferences.scope == scope else { continue }
                // The next word is usually on the same line, but the marker for this one would be late.
                let isLatest = self.marked?.range == range
                // While paused, leave the marker where it is once things have settled. One answer can be too late.
                let isDone = self.isPaused && max(moved, self.steady) + .seconds(rect == nil ? 5 : 1) < .now
                if isLatest || scope == .line { self.show(rect, lasting: isDone ? nil : .milliseconds(500)) }
                guard isLatest else { continue }
                if isDone { return self.pendingMark = nil }
                // Page Down, a keyboard shortcut or an edit can also move the text during a long word.
                self.pause = Task { try? await Task.sleep(for: rect == nil ? .seconds(2) : .milliseconds(250)) }
                await self.pause?.value
            }
        }
    }

    private func show(_ rect: CGRect?, lasting: Duration? = nil) {
        keepDisplayOn(rect != nil && !isPaused)
        if let rect { highlight.show(rect, with: preferences, lasting: lasting) } else { highlight.hide() }
    }

    /// The word that the page may scroll to now. While hover reads, the pointer would be over other text.
    var wordToFollow: NSRange? { active == .shortcut && !isPaused && pressedMouseButtons() == 0 ? marked?.range : nil }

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
        if playing == nil { active = nil; notice.hide(); onStatusChange?() }
    }

    func sampleMoved(to point: CGPoint) {
        guard preferences.hover else { return }
        moved(to: point, sample: true)
    }

    private func moved(to point: CGPoint, sample: Bool) {
        guard !recording, active == nil || active == .hover, NSEvent.pressedMouseButtons == 0,
              sample || banner.frame?.contains(point) != true, dwell.moved(to: point) else { return }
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
            } else if !NSApp.isActive, let now = self.pointer(),
                      hypot(point.x - now.x, point.y - now.y) < 6, self.banner.frame?.contains(now) != true {
                self.read(at: now, trigger: .hover)
            }
        }
    }

    /// Without a point, only a selection is read.
    func toggle(at point: CGPoint? = CGEvent(source: nil)?.location, local: Bool = false) {
        // A pending hover lookup must yield to a deliberate shortcut.
        if !speech.isPaused, playing != nil || active == .shortcut { stop(); return }
        read(at: point, trigger: .shortcut, local: local)
    }

    private func read(at point: CGPoint?, trigger: Trigger, local: Bool = false) {
        if trigger == .shortcut { stop() }
        let detail = preferences.captureDetail
        if local || NSApp.isActive {
            if let sampleView, let passage = sampleView.passage(at: point, detail: detail), point != nil || passage.isSelection {
                guard dwell.remember(passage, trigger: trigger) else { return }
                play(passage, trigger: trigger, source: .sample, previewSelection: sampleView.range(of: passage))
            } else if trigger == .shortcut {
                // Away from the text, use Listen's inline marker for the full sample.
                if let sample = sampleView?.passage(at: nil, detail: .lines) {
                    play(sample, trigger: .preview, source: .sample)
                } else {
                    feedback = nil
                    notice.show(accessWarning ?? L("empty"))
                    onStatusChange?()
                }
            }
            return
        }
        guard canRead(.frontmost, trigger: trigger) else { return }
        let previous = dwell.selectionToSkip(for: trigger)
        lookup(for: trigger, pointedApp: { point.flatMap { ReadingTarget.at($0) } }) { [capture, screen] in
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
        notice.hide()
        if active == nil { active = trigger; onStatusChange?() }
        // Hovering looks for text too often to load the model each time.
        if trigger == .shortcut {
            speech.prepare(provider: provider, quality: preferences.quality)
            notice.showLoading()
        }
        pendingRead = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let result = await ChromeCapture.$isHover.withValue(trigger == .hover) { await fetch() }
            guard !Task.isCancelled, let self else { return }
            let language = await self.otherLanguage(in: result)
            guard !Task.isCancelled else { return }
            self.pendingRead = nil
            let sameApp = NSWorkspace.shared.frontmostApplication?.processIdentifier == front
            if sameApp, case .found(let passage) = result, self.dwell.remember(passage, trigger: trigger) {
                self.play(passage, trigger: trigger, source: .external, language: language)
                return
            }
            if self.playing == nil { self.active = nil }
            self.notice.hide()
            // Confirm the window owner is actually denied before naming it.
            if sameApp, case .pointAccessDenied = result, !self.canRead(pointedApp(), trigger: trigger) { return }
            if trigger == .shortcut {
                self.feedback = nil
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
        // macOS has voices for Kazakh, but parry's interface isn't translated to it.
        if language.hasPrefix("kk") { return "Жасыл тотықұс теңіз үстімен ұшып барады." }
        let available = Bundle.main.localizations
        let preferred = Bundle.preferredLocalizations(from: available, forPreferences: [language, "en"]).first ?? "en"
        guard let url = Bundle.main.url(forResource: preferred, withExtension: "lproj"),
              let bundle = Bundle(url: url) else { return L("sample") }
        return bundle.localizedString(forKey: "sample", value: L("sample"), table: nil)
    }

    func preview() {
        if active != nil { stop(); return }
        let passage = sampleView?.passage(at: nil, detail: .words) ?? Passage(text: sample)
        play(passage, trigger: .preview, source: .sample, previewSelection: sampleView?.range(of: passage))
    }

    func preview(_ option: SpeechVoice) {
        let isPlaying = previewVoice == option.id
        stop()
        if isPlaying { return }
        play(Passage(text: sample(for: option.language)), trigger: .preview, source: .sample, previewVoice: option.id)
    }

    /// Not for a sample, as in the banner
    var canSkip: Bool { playing == .external }
    var canPause: Bool { playing != nil }
    var isPaused: Bool { speech.isPaused }
    /// What the media keys control: a reading that someone asked for or kept, but not a sample.
    var playback: MPNowPlayingPlaybackState {
        playing == .external && active == .shortcut ? isPaused ? .paused : .playing : .stopped
    }

    func togglePause() {
        guard canPause else { return }
        // A voice that failed during the pause says so now.
        if isPaused { keepReading(); speech.resume() } else { speech.pause(); keepReading() }
        updateBanner()
        // The menu can cover the word until it has closed, and the text may have moved during the pause.
        pendingMark?.cancel()
        pendingMark = nil
        mark()
        onStatusChange?()
    }

    /// After a control was used, a reading goes on until the user stops it, also when hover started it.
    private func keepReading() {
        cancelLookup()
        notice.hide()
        if active == .hover { active = .shortcut; onStatusChange?() }
    }

    func press(_ button: BannerButton) {
        switch button {
        case .playPause: togglePause()
        case .stop: stop()
        case .previous, .next:
            keepReading()
            speech.skip(forward: button == .next)
        case .slower, .faster:
            keepReading()
            setSpeed(min(1.6, max(0.6, ((speed + (button == .faster ? 0.1 : -0.1)) * 10).rounded() / 10)))
        }
    }

    private func setSpeed(_ speed: Double) {
        self.speed = speed
        speech.setSpeed(speed)
        updateBanner()
    }

    func updateBanner() {
        guard isAloud, preferences.banner else {
            // The text behind it isn't chosen either.
            if let frame = banner.frame, let pointer = pointer(), frame.contains(pointer) { dwell.silence(frame) }
            return banner.hide()
        }
        banner.show(speed: speed, isPaused: isPaused, places: preferences.bannerPlaces)
    }

    // Both the shortcut and hover can start in Settings or another app.
    private enum PlaybackSource { case sample, external }
    private var playing: PlaybackSource?

    /// The voice doesn't wait for the highlight.
    private func askForPositions(of passage: Passage, isHover: Bool) {
        Task.detached { [requestPositions] in await ChromeCapture.$isHover.withValue(isHover) { await requestPositions(passage) } }
    }

    private func play(_ passage: Passage, trigger: Trigger, source: PlaybackSource,
                      previewSelection: NSRange? = nil, previewVoice: String? = nil, language: String? = nil) {
        // Kokoro's files can also be deleted in the Finder, or come back.
        if (provider == .kokoro) != (voices == speech.voices(for: .kokoro)) { refreshVoices() }
        generation &+= 1
        pendingHover?.cancel()
        // The sample has its own marker.
        marked = source == .sample ? nil : (passage, PositionFinder(passage), nil)
        if source == .external, preferences.scope != .off { askForPositions(of: passage, isHover: trigger == .hover) }
        // After the shortcut, it can stay until the voice starts.
        if trigger != .shortcut { notice.hide() }
        active = trigger
        playing = source
        self.previewVoice = previewVoice
        previewRange = nil
        feedback = nil
        speed = preferences.speed
        isAloud = isAloud && source == .external
        onStatusChange?()
        let current = generation
        let speaker = language.flatMap(otherVoice) ?? (provider: provider, id: previewVoice ?? voice)
        speech.speak(passage.text, provider: speaker.provider, voice: speaker.id, speed: speed, quality: preferences.quality) {
            [weak self] range in
            // A picker preview can use a different language from the sample on screen.
            guard let self, self.generation == current, previewVoice == nil else { return }
            self.notice.hide()
            if source == .sample {
                self.previewRange = previewRangeInSample(range, selection: previewSelection)
            } else {
                self.marked?.range = range
                if !self.isAloud { self.isAloud = true }
            }
        } completion: { [weak self] result in
            guard let self, self.generation == current else { return }
            self.playing = nil
            self.isAloud = false
            self.marked = nil
            self.notice.hide()
            self.previewRange = nil
            self.previewVoice = nil
            let message: String? = switch result {
            case .completed: nil
            case .empty: L("empty")
            case .failed: L("failed")
            }
            // Settings shows its own message below the sample.
            if self.active == .shortcut, source == .external, let message { self.notice.show(message) }
            // A voice can fail while nobody looks at the pointer.
            if source == .sample || result == .failed { self.feedback = message }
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
        isAloud = false
        marked = nil
        notice.hide()
        previewRange = nil
        previewVoice = nil
        active = nil
        onStatusChange?()
    }
}
