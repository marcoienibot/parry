import Carbon.HIToolbox
import AppKit
import Combine
import ParryCore
import SwiftUI

enum Trigger { case hover, shortcut, preview }

/// Schedule work only at a new dwell point. Tiny hand movements should neither
/// delay the dwell forever nor start the same line again.
struct Dwell {
    private var anchor: CGPoint?
    private var lastLine: CGRect?

    mutating func moved(to point: CGPoint) -> Bool {
        if let lastLine {
            if lastLine.insetBy(dx: -3, dy: -3).contains(point) { return false }
            self.lastLine = nil
        }
        if let anchor, hypot(anchor.x - point.x, anchor.y - point.y) < 5 { return false }
        anchor = point
        return true
    }

    mutating func remember(_ passage: Passage) {
        lastLine = passage.isSelection ? nil : passage.lines.first?.rect
    }
}

@MainActor final class Reader: ObservableObject {
    @Published var preferences = Preferences.load() {
        didSet {
            guard oldValue != preferences else { return }
            preferences.save()
            if oldValue.hover != preferences.hover || oldValue.delay != preferences.delay { configureHover() }
            if oldValue.providerID != preferences.providerID || oldValue.voices != preferences.voices {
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
    @Published private(set) var active: Trigger?
    @Published private(set) var feedback: String?
    @Published private(set) var recording = false
    @Published private(set) var shortcutError: String?
    @Published private(set) var previewRange: NSRange?
    var onStatusChange: (() -> Void)?
    var showPermissions: (() -> Void)?
    private let hotKey = HotKey()
    private let speech = SpeechEngine()
    private let capture = TextCapture()
    private let highlight = Highlight()
    private var keyMonitor: Any?
    private var movementMonitor: Any?
    private var dwell = Dwell()
    private var lastSelection: Int?
    private var pendingHover: Task<Void, Never>?
    private var pendingRead: Task<Void, Never>?
    private var generation = 0

    var voice: String {
        let saved = preferences.voices[preferences.providerID]
        return voices.first(where: { $0.id == saved })?.id ?? voices.first?.id ?? ""
    }

    func start() {
        hotKey.action = { [weak self] in self?.toggle() }
        if !hotKey.register(preferences.shortcut) { shortcutError = L("taken") }
        configureHover()
        refreshVoices()
    }

    func refreshVoices() {
        voices = speech.voices(for: preferences.provider)
    }

    func refreshPermissions() {
        access = AXIsProcessTrusted()
        screen = CGPreflightScreenCaptureAccess()
    }

    func request(_ accessibility: Bool) {
        if accessibility {
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
            _ = AXIsProcessTrustedWithOptions(options as CFDictionary)
        } else {
            _ = CGRequestScreenCaptureAccess()
        }
        refreshPermissions()
    }

    func openPrivacy(_ accessibility: Bool) {
        let pane = accessibility ? "Accessibility" : "ScreenCapture"
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }

    func beginRecording() {
        guard !recording else { return }
        stop()
        recording = true
        shortcutError = nil
        hotKey.unregister()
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
    }

    private func configureHover() {
        if let movementMonitor { NSEvent.removeMonitor(movementMonitor) }
        movementMonitor = nil
        resetHover()
        if active == .hover { stop() }
        guard preferences.hover else { return }
        movementMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDown, .scrollWheel]) {
            [weak self] event in
            guard let self else { return }
            if event.type == .mouseMoved { self.moved() }
            else {
                self.resetHover()
                if self.active == .hover { self.stop() }
                else { self.highlight.hide() }
            }
        }
    }

    func resetHover() {
        pendingHover?.cancel()
        dwell = Dwell()
        lastSelection = nil
    }

    private func moved() {
        guard !recording, active == nil || active == .hover, NSEvent.pressedMouseButtons == 0,
              let point = CGEvent(source: nil)?.location, dwell.moved(to: point) else { return }
        pendingHover?.cancel()
        if active == .hover && pendingRead != nil { stop() }
        let delay = preferences.delay
        pendingHover = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard let self, !self.recording, self.active == nil || self.active == .hover,
                  let now = CGEvent(source: nil)?.location, hypot(point.x - now.x, point.y - now.y) < 6,
                  NSEvent.pressedMouseButtons == 0, !NSApp.isActive else { return }
            self.read(at: now, trigger: .hover)
        }
    }

    func toggle(at point: CGPoint? = nil) {
        if active != nil { stop(); return }
        guard let point = point ?? CGEvent(source: nil)?.location else { return }
        read(at: point, trigger: .shortcut)
    }

    private func read(at point: CGPoint, trigger: Trigger) {
        refreshPermissions()
        guard access || screen else {
            if trigger == .shortcut { feedback = L("missing"); showPermissions?() }
            return
        }
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        pendingRead?.cancel()
        if trigger == .shortcut { stop() }
        if active == nil { active = trigger; onStatusChange?() }
        pendingRead = Task { [weak self, capture, screen] in
            let passage = await capture.read(at: point, allowOCR: screen)
            guard !Task.isCancelled, let self else { return }
            self.pendingRead = nil
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == front, let passage else {
                if trigger == .shortcut { self.feedback = L("empty") }
                if !self.playing { self.active = nil; self.onStatusChange?() }
                return
            }
            if trigger == .hover {
                self.dwell.remember(passage)
                if passage.isSelection && self.lastSelection == passage.text.hashValue {
                    if !self.playing { self.active = nil; self.onStatusChange?() }
                    return
                }
                self.lastSelection = passage.isSelection ? passage.text.hashValue : nil
            }
            self.play(passage, trigger: trigger)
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
        play(Passage(text: sample), trigger: .preview)
    }

    private var playing = false

    private func play(_ passage: Passage, trigger: Trigger) {
        stop()
        active = trigger
        playing = true
        feedback = nil
        onStatusChange?()
        let current = generation
        speech.speak(passage.text, provider: preferences.provider, voice: voice, speed: preferences.speed) {
            [weak self] range in
            guard let self, self.generation == current else { return }
            if trigger == .preview { self.previewRange = range }
            else if let rect = passage.bounds(for: range, scope: self.preferences.scope) {
                self.highlight.show(rect, with: self.preferences)
            } else { self.highlight.hide() }
        } completion: { [weak self] success in
            guard let self, self.generation == current else { return }
            self.playing = false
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
        playing = false
        highlight.hide()
        previewRange = nil
        active = nil
        onStatusChange?()
    }
}
