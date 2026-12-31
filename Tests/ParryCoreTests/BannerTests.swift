import Carbon.HIToolbox
import AppKit
import MediaPlayer
import AVFoundation
import IOKit.pwr_mgt
import Testing
@testable import ParryCore
@testable import parry

private let screen = CGRect(x: -1000, y: 50, width: 1000, height: 600), usual = BannerCard.size

@Test func bannerStartsLowAndKeepsItsPlaceOnAScreenOfAnySize() {
    let layout = BannerLayout(screen: screen)
    let first = layout.frame(for: nil)
    #expect(first == CGRect(x: -500 - usual.width / 2, y: 72, width: usual.width, height: usual.height))
    #expect(layout.frame(for: layout.place(of: first)) == first)
    let corner = CGRect(x: -usual.width * 1.5, y: 650 - usual.height * 2, width: usual.width * 1.5, height: usual.height * 2)
    let place = layout.place(of: corner)
    #expect(place == BannerPlace(x: 1, y: 1, width: 1.5, height: 2))
    let other = CGRect(x: 0, y: 0, width: 3000, height: 2000)
    #expect(BannerLayout(screen: other).frame(for: place) == CGRect(x: 3000 - corner.width, y: 2000 - corner.height, width: corner.width, height: corner.height))
    // A screen that is too small, and values from a damaged file
    for size in [CGSize(width: 200, height: 40), CGSize(width: 400, height: 300)] {
        for place in [nil, place, BannerPlace(x: 7, y: -3, width: 0, height: 900)] {
            let area = CGRect(origin: CGPoint(x: 10, y: 10), size: size)
            #expect(area.contains(BannerLayout(screen: area).frame(for: place)))
        }
    }
}

@Test func bannerMovesAndResizesWithinItsScreen() {
    let layout = BannerLayout(screen: screen), frame = CGRect(x: -700, y: 300, width: 400, height: 100)
    func drag(_ dx: CGFloat, _ dy: CGFloat, _ edge: BannerLayout.Edge? = nil) -> CGRect {
        layout.drag(frame, by: CGVector(dx: dx, dy: dy), from: edge)
    }
    #expect(drag(30, -20) == frame.offsetBy(dx: 30, dy: -20))
    #expect(drag(-900, 900) == CGRect(x: -1000, y: 550, width: 400, height: 100))
    #expect(drag(900, -900) == CGRect(x: -400, y: 50, width: 400, height: 100))
    #expect(drag(50, 30, .right) == CGRect(x: -700, y: 300, width: 450, height: 100))
    #expect(drag(50, 30, .topLeft) == CGRect(x: -650, y: 300, width: 350, height: 130))
    #expect(drag(9000, -9000, .bottomRight) == CGRect(x: -700, y: 50, width: 700, height: 350))
    // The opposite edge stays when it can't get smaller.
    let least = CGSize(width: usual.width * 0.75, height: usual.height * 0.75)
    #expect(drag(9000, 9000, .bottomLeft) == CGRect(x: -300 - least.width, y: 400 - least.height, width: least.width, height: least.height))
}

@Test func bannerHasEightEdgesAroundItsButtons() {
    typealias Edge = BannerLayout.Edge
    for size in [usual, CGSize(width: usual.width * 0.75, height: usual.height * 0.75), CGSize(width: 900, height: 400)] {
        let xs = [1, size.width / 2, size.width - 1], ys = [size.height - 1, size.height / 2, 1]
        let edges = ys.map { y in xs.map { BannerLayout.edge(at: CGPoint(x: $0, y: y), in: size) } }
        #expect(edges == [[.topLeft, .top, .topRight], [.left, nil, .right], [.bottomLeft, .bottom, .bottomRight]])
        #expect(BannerLayout.edge(at: CGPoint(x: 9, y: size.height / 2), in: size) == nil)
    }
}

/// The smallest, usual and double size, then very wide, very tall and large
@Test(arguments: [(0.75, 0.75), (1, 1), (2, 2), (3, 0.75), (0.75, 5), (3, 5)] as [(CGFloat, CGFloat)])
@MainActor func wholeButtonsClickAndEveryEdgeResizes(width: CGFloat, height: CGFloat) async throws {
    _ = NSApplication.shared
    var clicks = [BannerButton]()
    let state = BannerState(), view = BannerView(rootView: BannerCard(state: state) { clicks.append($0) })
    let window = NSWindow(contentRect: CGRect(x: 200, y: 200, width: (usual.width * width).rounded(), height: usual.height * height),
                          styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.alphaValue = 0
    window.contentView = view
    window.orderFrontRegardless()
    defer { window.close() }
    view.layout = BannerLayout(screen: CGRect(x: 0, y: 0, width: 3000, height: 2000))
    try #require(try await eventually { state.frames.count == 6 })
    let frame = window.frame, frames = state.frames

    func send(_ type: NSEvent.EventType, _ point: CGPoint) throws {
        let place = window.convertPoint(fromScreen: CGPoint(x: frame.minX + point.x, y: frame.minY + point.y))
        let event = try #require(NSEvent.mouseEvent(with: type, location: place, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0))
        if type == .mouseMoved { view.mouseMoved(with: event) } else { window.sendEvent(event) }
    }
    func press(_ start: CGPoint, _ end: CGPoint) throws {
        try send(.leftMouseDown, start)
        try send(.leftMouseDragged, end)
        try send(.leftMouseUp, end)
    }
    for (button, area) in frames {
        let inside = CGRect(x: area.minX, y: frame.height - area.maxY, width: area.width, height: area.height).insetBy(dx: 1, dy: 1)
        for (x, y) in [(inside.minX, inside.minY), (inside.maxX, inside.minY), (inside.minX, inside.maxY), (inside.maxX, inside.maxY)] {
            try send(.mouseMoved, CGPoint(x: x, y: y))
            #expect(state.hovered == button, "\(button) \(x) \(y)")
            // An unsteady hand can slip to the other side of the button.
            try press(CGPoint(x: x, y: y), CGPoint(x: inside.midX * 2 - x, y: inside.midY * 2 - y))
            #expect(clicks == [button] && window.frame == frame, "\(button) \(x) \(y)")
            clicks = []
            window.setFrame(frame, display: true)
        }
    }
    // The edge of a button that is turned off doesn't resize the banner either.
    state.speed = 0.6
    let slower = try #require(frames[.slower]), top = CGPoint(x: slower.midX, y: frame.height - slower.minY - 1)
    try press(top, CGPoint(x: top.x + 20, y: top.y + 20))
    #expect(clicks.isEmpty && window.frame == frame.offsetBy(dx: 20, dy: 20))
    window.setFrame(frame, display: true)

    for x in [-1, 0, 1] as [CGFloat] {
        for y in [-1, 0, 1] as [CGFloat] where x != 0 || y != 0 {
            let start = CGPoint(x: frame.width / 2 + x * (frame.width / 2 - 1), y: frame.height / 2 + y * (frame.height / 2 - 1))
            try press(start, CGPoint(x: start.x + 20 * x, y: start.y + 20 * y))
            #expect(window.frame == CGRect(x: frame.minX - (x < 0 ? 20 : 0), y: frame.minY - (y < 0 ? 20 : 0),
                                           width: frame.width + 20 * abs(x), height: frame.height + 20 * abs(y)), "\(x) \(y)")
            #expect(clicks.isEmpty)
            window.setFrame(frame, display: true)
            #expect(try await eventually { state.frames == frames })
        }
    }
}

/// Whether macOS has a request from this process
func keepsDisplayOn() -> Bool {
    var list: Unmanaged<CFDictionary>?
    guard IOPMCopyAssertionsByProcess(&list) == kIOReturnSuccess else { return false }
    let own = (list?.takeRetainedValue() as? [Int32: [[String: Any]]])?[getpid()] ?? []
    return own.contains { $0[kIOPMAssertionTypeKey] as? String == kIOPMAssertPreventUserIdleDisplaySleep }
}

/// A reader with a Mac voice that only speaks when it's told to.
@MainActor private final class Reading {
    let store: TestDefaults, voice = SilentSynthesizer(), engine = SpeechEngine(), reader: Reader
    var pointer: CGPoint? { get { place.point } set { place.point = newValue } }
    private final class Place { var point: CGPoint? }
    private let place = Place()

    init(store: TestDefaults = TestDefaults()) {
        _ = NSApplication.shared
        self.store = store
        engine.synthesizer = voice
        var preferences = Preferences.load(from: store)
        preferences.provider = .system
        preferences.save(to: store)
        reader = Reader(store: store, checkAccess: { _ in true }, pointer: { [place] in place.point }, speech: engine)
    }

    func start(_ trigger: Trigger = .shortcut, _ passage: Passage = Passage(text: "It rained. The river rose over the bridge. We slept.")) async throws {
        let count = voice.queue.count
        reader.lookup(for: trigger) { .found(passage) }
        try #require(try await eventually { voice.queue.count > count })
    }

    func say(_ word: String) async {
        let part = voice.queue.last!
        engine.speechSynthesizer(voice, willSpeakRangeOfSpeechString: (part.speechString as NSString).range(of: word), utterance: part)
        await Task { @MainActor in }.value
    }

    func finish() async {
        engine.speechSynthesizer(voice, didFinish: voice.queue.last!)
        await Task { @MainActor in }.value
    }

    var spoken: String? { reader.marked.flatMap { marked in marked.range.map { (marked.passage.text as NSString).substring(with: $0) } } }
    var panel: NSPanel? { NSApp.windows.lazy.compactMap { $0 as? NSPanel }.first { $0.isVisible && self.reader.banner.owns($0) } }
    var view: BannerView? { panel?.contentView as? BannerView }

    /// Presses the mouse at a point from the lower left, then lets go after moving by `drag`.
    func press(at start: CGPoint, drag: CGVector = .zero) throws {
        let panel = try #require(panel)
        func event(_ type: NSEvent.EventType, _ delta: CGVector) throws -> NSEvent {
            // The panel can have moved since.
            let point = panel.convertPoint(fromScreen: CGPoint(x: origin.x + start.x + delta.dx, y: origin.y + start.y + delta.dy))
            return try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0))
        }
        let origin = panel.frame.origin
        // Through the window, where SwiftUI could also handle the event
        panel.sendEvent(try event(.leftMouseDown, .zero))
        if drag != .zero {
            panel.sendEvent(try event(.leftMouseDragged, CGVector(dx: drag.dx / 2, dy: drag.dy / 2)))
            panel.sendEvent(try event(.leftMouseDragged, drag))
        }
        panel.sendEvent(try event(.leftMouseUp, drag))
    }

    func center(of button: BannerButton) async throws -> CGPoint {
        let view = try #require(view), state = view.rootView.state
        view.layoutSubtreeIfNeeded()
        try #require(try await eventually { state.frames.count == 6 })
        let frame = try #require(state.frames[button])
        return CGPoint(x: frame.midX, y: view.bounds.height - frame.midY)
    }

    func click(_ button: BannerButton) async throws { try press(at: await center(of: button)) }
}

@Suite(.serialized, .onScreen) struct BannerTests {

@Test(arguments: [Trigger.shortcut, .hover]) @MainActor func bannerShowsWhileAnotherAppsTextIsReadAloud(trigger: Trigger) async throws {
    let reading = Reading(), reader = reading.reader
    defer { reader.stop() }
    try await reading.start(trigger)
    #expect(reading.panel == nil)
    await reading.say("It")
    let panel = try #require(reading.panel)
    #expect(!panel.canBecomeKey && !panel.canBecomeMain && !panel.isKeyWindow && !NSApp.isActive)
    #expect(panel.styleMask.contains(.nonactivatingPanel) && panel.collectionBehavior.isSuperset(of: [.canJoinAllSpaces, .fullScreenAuxiliary]))
    #expect(panel.level > .floating && !panel.hidesOnDeactivate && panel.sharingType == .none)
    reader.togglePause()
    #expect(reading.panel != nil && reading.view?.rootView.state.isPaused == true)
    reader.togglePause()
    #expect(reading.view?.rootView.state.isPaused == false)
    reader.preferences.banner = false
    #expect(reading.panel == nil)
    reader.preferences.banner = true
    #expect(reading.panel != nil)
    await reading.finish()
    #expect(reader.active == nil && reading.panel == nil)

    try await reading.start(trigger)
    await reading.say("It")
    try await reading.click(.stop)
    #expect(reader.active == nil && reading.panel == nil)
    reader.preferences.banner = false
    try await reading.start(trigger)
    await reading.say("It")
    #expect(reading.panel == nil)
}

@Test @MainActor func theDisplayStaysOnWhileTheHighlightFollowsTheVoice() async throws {
    let reading = Reading(), reader = reading.reader
    defer { reader.stop() }
    func staysOn(_ expected: Bool, _ comment: Comment) async throws {
        #expect(try await eventually { keepsDisplayOn() == expected }, comment)
    }
    let text = "It rained. The river rose over the bridge. We slept."
    let line = TextBox(range: NSRange(location: 0, length: text.utf16.count), rect: CGRect(x: 50, y: 50, width: 90, height: 20))
    for end in ["finish", "stop"] {
        try await reading.start(.shortcut, Passage(text: text, lines: [line]))
        try await staysOn(false, "before the first word")
        await reading.say("It")
        try await staysOn(true, "reading")
        reader.togglePause()
        try await staysOn(false, "paused")
        reader.press(.next)
        try await staysOn(false, "skipped while paused")
        reader.togglePause()
        try await staysOn(true, "resumed")
        reader.preferences.scope = .off
        try await staysOn(false, "Follow off")
        reader.preferences.scope = .line
        try await staysOn(true, "Follow on")
        if end == "stop" { reader.stop() } else {
            try #require(try await eventually { reading.voice.queue.last?.speechString.hasPrefix("The") == true })
            await reading.finish()
        }
        try await staysOn(false, "\(end)")
        #expect(reader.active == nil)
    }
    // Without a place, there's no marker to follow.
    try await reading.start(.shortcut, Passage(text: text, isSelection: true))
    await reading.say("It")
    #expect(reader.marked?.range != nil)
    try await staysOn(false, "no place")
    reader.stop()
    reader.preview()
    await reading.say(String(reader.sample.prefix(3)))
    #expect(reader.previewRange != nil)
    try await staysOn(false, "sample")
}

@Test @MainActor func bannerStaysAwayFromSamples() async throws {
    let reading = Reading(), reader = reading.reader
    defer { reader.stop() }
    reader.preview()
    await reading.say(String(reader.sample.prefix(3)))
    #expect(reader.previewRange != nil && reading.panel == nil)
}

// Never updates the keys while something plays. macOS would send the keys of this Mac to the tests.
@Test @MainActor func mediaKeysControlAReadingThatSomeoneAskedForAndNothingElse() async throws {
    let reading = Reading(), reader = reading.reader, voice = reading.voice
    var states = [MPNowPlayingPlaybackState]()
    reader.onStatusChange = { if states.last != reader.playback { states.append(reader.playback) } }
    defer {
        reader.stop()
        reader.onStatusChange = nil
    }
    func press(_ command: KeyPath<MPRemoteCommandCenter, MPRemoteCommand>) { MediaKeys.actions[command]!(reader) }

    reader.preview()
    await reading.say(String(reader.sample.prefix(3)))
    #expect(reader.playback == .stopped)
    reader.stop()
    try await reading.start()
    await reading.say("rained")
    // Headphones can ask for what is already the case.
    press(\.playCommand)
    #expect(voice.pauses == 0)
    press(\.pauseCommand)
    press(\.pauseCommand)
    #expect(reader.isPaused && voice.pauses == 1 && reading.view?.rootView.state.isPaused == true)
    press(\.playCommand)
    #expect(!reader.isPaused && voice.continues == 1)
    press(\.togglePlayPauseCommand)
    press(\.nextTrackCommand)
    #expect(reader.isPaused && reading.spoken == "The")
    press(\.previousTrackCommand)
    #expect(reader.isPaused && reading.spoken == "It")
    press(\.togglePlayPauseCommand)
    #expect(!reader.isPaused)
    reader.stop()
    #expect(states == [.stopped, .playing, .paused, .playing, .paused, .playing, .stopped])

    // Hover only takes the keys once its reading is kept and plays. The Mac can also pause it when it goes to sleep.
    let keys = MediaKeys(reader: reader)
    for button in [BannerButton.playPause, .next] {
        states = []
        try await reading.start(.hover)
        await reading.say("It")
        #expect(states == [.stopped])
        reader.press(button)
        #expect(states == [.stopped, button == .next ? .playing : .paused])
        if button == .playPause {
            keys.update()
            #expect(keys.targets.isEmpty)
            reader.press(.playPause)
            #expect(states.last == .playing)
        }
        reader.stop()
        #expect(states.last == .stopped)
    }
    let count = voice.queue.count
    for command in MediaKeys.actions.keys { press(command) }
    #expect(reader.active == nil && !reader.isPaused && voice.queue.count == count)
}

@Test @MainActor func bannerChangesTheSpeedOfThisReadingOnly() async throws {
    let reading = Reading(), reader = reading.reader
    defer { reader.stop() }
    reader.preferences.speed = 1.4
    func rate() -> Double? {
        (6...20).map { Double($0) / 10 }.first { SpeechEngine.utteranceRate(at: $0) == reading.voice.queue.last!.rate }
    }
    func shown() -> Double? { reading.view?.rootView.state.speed }
    try await reading.start()
    await reading.say("It")
    for _ in 0..<3 { try await reading.click(.faster) }
    #expect(shown() == 1.6 && reading.view?.rootView.state.isEnabled(.faster) == false)
    // A Mac voice starts over at its next word.
    try #require(try await eventually { reading.voice.stops == [.word] })
    reading.engine.speechSynthesizer(reading.voice, didCancel: reading.voice.queue.last!)
    try #require(try await eventually { reading.voice.queue.count == 2 })
    #expect(rate() == 1.6)
    try await reading.click(.slower)
    try await reading.click(.next)
    try #require(try await eventually { reading.voice.queue.count == 3 })
    #expect(rate() == 1.5 && shown() == 1.5)
    #expect(reader.preferences.speed == 1.4 && Preferences.load(from: reading.store).speed == 1.4)

    try await reading.start()
    #expect(rate() == 1.4)
    await reading.say("It")
    #expect(shown() == 1.4)
    for _ in 0..<9 { reader.press(.slower) }
    #expect(shown() == 0.6 && reading.view?.rootView.state.isEnabled(.slower) == false)
    // The slider in Settings replaces it.
    reader.preferences.speed = 1.2
    #expect(shown() == 1.2)
    try await reading.click(.previous)
    try #require(try await eventually { reading.voice.queue.count == 5 })
    #expect(rate() == 1.2)
}

@Test @MainActor func aPressOnTheBannerIsAClickUnlessItBecomesADrag() async throws {
    let reading = Reading(), reader = reading.reader
    defer { reader.stop() }
    try await reading.start()
    await reading.say("It")
    let start = try #require(reading.panel).frame, next = try await reading.center(of: .next)
    #expect(start.width == usual.width && start.height == usual.height)
    try reading.press(at: next, drag: CGVector(dx: 2, dy: 2))
    #expect(reading.spoken == "The" && reading.panel?.frame == start)
    try reading.press(at: next, drag: CGVector(dx: -40, dy: 60))
    #expect(reading.spoken == "The" && reading.panel?.frame == start.offsetBy(dx: -40, dy: 60))
    // Between the buttons, a click does nothing.
    let frames = try #require(reading.view).rootView.state.frames
    let groups = [[BannerButton.previous, .next], [.slower, .faster]].map { $0.compactMap { frames[$0] }.reduce(CGRect.null) { $0.union($1) } }
        .sorted { $0.minX < $1.minX }
    let gap = (groups[0].maxX + groups[1].minX) / 2
    try reading.press(at: CGPoint(x: gap, y: next.y))
    #expect(reading.spoken == "The" && !reader.isPaused && reading.view?.rootView.state.speed == 1)
    try reading.press(at: CGPoint(x: start.width - 2, y: start.height - 2), drag: CGVector(dx: 100, dy: 48))
    let frame = CGRect(x: start.minX - 40, y: start.minY + 60, width: start.width + 100, height: start.height + 48)
    #expect(reading.panel?.frame == frame)
    try await reading.click(.playPause)
    #expect(reader.isPaused)

    // The next reading finds it there, also after parry was opened again.
    reader.stop()
    for reading in [reading, Reading(store: reading.store)] {
        try await reading.start()
        await reading.say("It")
        let shown = try #require(reading.panel).frame
        #expect(abs(shown.minX - frame.minX) <= 1 && abs(shown.minY - frame.minY) <= 1 && shown.size == frame.size)
        reading.reader.stop()
    }
    reader.restoreDefaults()
    #expect(reader.preferences.bannerPlaces.isEmpty)
}

@Test @MainActor func voiceOverFindsTheButtonsOfTheBanner() async throws {
    let reading = Reading()
    defer { reading.reader.stop() }
    try await reading.start()
    await reading.say("It")
    func elements(in element: AXUIElement) -> [AXUIElement] {
        [element] + (element.value(kAXChildrenAttribute) as? [AXUIElement] ?? []).flatMap(elements)
    }
    if !NSApplication.shared.isRunning { NSApp.finishLaunching() }
    let windows = try #require(AXUIElementCreateApplication(getpid()).value(kAXWindowsAttribute) as? [AXUIElement])
    let banner = try #require(windows.first { $0.value(kAXTitleAttribute) as? String == "parry" })
    let buttons = elements(in: banner).filter { $0.role == kAXButtonRole }
    #expect(buttons.map { $0.value(kAXDescriptionAttribute) as? String } ==
        ["previousSentence", "pause", "nextSentence", "slower", "faster", "stop"].map { L($0) })
}

@Test @MainActor func bannerDoesNotDisturbAHoverReading() async throws {
    let reading = Reading(), reader = reading.reader
    defer { reader.stop() }
    // Text from an image loses its highlight for good once something moves.
    try await reading.start(.hover, Passage(text: "It rained. We slept.", lines: [TextBox(range: NSRange(location: 0, length: 20), rect: CGRect(x: 50, y: 50, width: 90, height: 20))]))
    await reading.say("It")
    let panel = try #require(reading.panel)
    for type in [NSEvent.EventType.leftMouseDown, .rightMouseDown] {
        let click = try #require(NSEvent.mouseEvent(with: type, location: CGPoint(x: 5, y: 5), modifierFlags: [], timestamp: 0,
            windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0))
        reader.pointerInteraction(click, local: true)
        #expect(reader.active == .hover && reader.marked != nil)
    }
    let height = try #require(NSScreen.screens.first).frame.height
    #expect(reader.banner.frame == CGRect(x: panel.frame.minX, y: height - panel.frame.maxY, width: usual.width, height: usual.height))
    // The pointer passed other text on its way. The app answers late.
    let (answers, answer) = AsyncStream.makeStream(of: CaptureResult.self)
    reader.lookup(for: .hover) { await answers.first { _ in true } ?? .blocked }
    let enter = try #require(NSEvent.enterExitEvent(with: .mouseEntered, location: CGPoint(x: 5, y: 5), modifierFlags: [], timestamp: 0,
        windowNumber: panel.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil))
    try #require(reading.view).mouseEntered(with: enter)
    answer.yield(.found(Passage(text: "Another text")))
    try await Task.sleep(for: .milliseconds(100))
    #expect(reader.marked?.passage.text == "It rained. We slept." && reader.active == .hover)
    // After a control was used, the pointer can go anywhere.
    try await reading.click(.next)
    #expect(reader.active == .shortcut && reading.spoken == "We")
}

@Test(arguments: [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification])
@MainActor func nothingSpeaksAfterTheMacWakesUpUntilItIsAskedTo(absence: Notification.Name) async throws {
    let reading = Reading(), reader = reading.reader, voice = reading.voice
    defer { reader.stop() }
    reader.preferences.shortcut = Shortcut(code: UInt32(kVK_ANSI_7), modifiers: UInt32(optionKey | cmdKey | controlKey | shiftKey))
    reader.start()
    func leave() { NSWorkspace.shared.notificationCenter.post(name: absence, object: NSWorkspace.shared) }
    for trigger in [Trigger.shortcut, .hover] {
        // Before the voice starts, and during a word
        for isHeard in [false, true] {
            try await reading.start(trigger)
            if isHeard { await reading.say("rained") }
            let count = voice.queue.count, pauses = voice.pauses
            // Hover already looks for another line.
            let (answers, answer) = AsyncStream.makeStream(of: CaptureResult.self)
            if trigger == .hover { reader.lookup(for: .hover) { await answers.first { _ in true } ?? .blocked } }
            leave()
            // The Mac doesn't wait for anything that comes later.
            #expect(reader.isPaused && voice.pauses == pauses + 1)
            leave()
            #expect(reader.isPaused && voice.continues == 0)
            answer.yield(.found(Passage(text: "Another text")))
            try await Task.sleep(for: .milliseconds(50))
            #expect(reader.isPaused && voice.queue.count == count)
            #expect(reader.marked?.passage.text.hasPrefix("It rained") == true)
            reader.stop()
        }
        let count = voice.queue.count, (answers, answer) = AsyncStream.makeStream(of: CaptureResult.self)
        reader.lookup(for: trigger) { await answers.first { _ in true } ?? .blocked }
        leave()
        #expect(reader.active == nil && !reader.isPaused)
        answer.yield(.found(Passage(text: "Another text")))
        try await Task.sleep(for: .milliseconds(50))
        #expect(reader.active == nil && voice.queue.count == count)
    }
    // A line that a click silenced stays quiet.
    let line = TextBox(range: NSRange(location: 0, length: 10), rect: CGRect(x: 100, y: 100, width: 400, height: 20))
    try await reading.start(.hover, Passage(text: "It rained.", lines: [line]))
    reader.pointerInteraction(.leftMouseDown)
    leave()
    let quiet = voice.queue.count
    reader.lookup(for: .hover) { .found(Passage(text: "It rained.", lines: [line])) }
    #expect(try await eventually { reader.active == nil } && voice.queue.count == quiet)
    // The pointer rests on the sample.
    let sample = SampleText(frame: CGRect(x: 0, y: 0, width: 200, height: 40)), count = voice.queue.count
    sample.string = "One two"
    sample.setSelectedRange(NSRange(location: 0, length: 3))
    let window = try await hittableWindow(sample.frame.size, sample)
    defer { window.close() }
    reader.sampleView = sample
    reader.preferences.delay = 0.2
    reader.preferences.hover = true
    for isAway in [true, false] {
        reader.sampleMoved(to: CGPoint(x: isAway ? 10 : 20, y: 10))
        if isAway { leave() }
        try await Task.sleep(for: .milliseconds(400))
        #expect(voice.queue.count == (isAway ? count : count + 1))
    }
}

@Test(arguments: [true, false]) @MainActor func textBehindTheBannerStaysQuietOnceItHides(isStopped: Bool) async throws {
    let reading = Reading(), reader = reading.reader
    defer { reader.stop() }
    for isOver in [false, true] {
        try await reading.start()
        await reading.say("It")
        let frame = try #require(reader.banner.frame), count = reading.voice.queue.count
        reading.pointer = CGPoint(x: frame.midX, y: isOver ? frame.midY : frame.minY - 20)
        if isStopped { try await reading.click(.stop) } else { await reading.finish() }
        #expect(reader.active == nil && reader.banner.frame == nil)
        let line = TextBox(range: NSRange(location: 0, length: 6), rect: frame)
        reader.lookup(for: .hover) { .found(Passage(text: "Behind", lines: [line])) }
        if isOver { try await Task.sleep(for: .milliseconds(100)) }
        #expect(try await eventually { reading.voice.queue.count == (isOver ? count : count + 1) })
    }
}

}
