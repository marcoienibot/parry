import AppKit
import Testing
@testable import ParryCore
@testable import parry

@Test @MainActor func theIntroductionOpensOnceUntilItIsClosed() {
    let store = TestDefaults()
    #expect(Onboarding.pending(in: store) == .voice)
    let reader = Reader(store: store, checkAccess: { _ in false })
    let window = OnboardingWindow(Onboarding(reader: reader, store: store), navigation: Navigation(), reader: reader)
    // parry could crash before it saves the first step.
    #expect(Onboarding.pending(in: store) == .voice)
    for step in Onboarding.Step.allCases {
        window.progress.step = step
        #expect(Onboarding.pending(in: store) == step)
        #expect(window.accessibilityTitle() == step.spokenTitle())
    }
    let labels = ["step": "Schritt %1$@ von %2$@", "allowReading": "In anderen Apps vorlesen"]
    #expect(Onboarding.Step.access.spokenTitle { labels[$0] ?? $0 } == "Schritt 2 von 3. In anderen Apps vorlesen")
    window.progress.step = .access
    window.close()
    #expect(Onboarding.pending(in: store) == nil)

    // Someone who already used an older version
    let existing = TestDefaults()
    existing.set(true, forKey: "introduced")
    #expect(Onboarding.pending(in: existing) == nil)
    existing.set(99, forKey: "onboarding")
    #expect(Onboarding.pending(in: existing) == .voice)
}

@MainActor private func openIntroduction(_ store: TestDefaults) throws -> (AppDelegate, OnboardingWindow) {
    _ = NSApplication.shared
    let app = AppDelegate(reader: Reader(store: store, checkAccess: { _ in false }), store: store)
    app.showOnboarding()
    return (app, try #require(app.onboarding))
}

/// macOS can ask to quit and reopen parry after allowing Screen Recording.
@Test @MainActor func quittingKeepsTheStepOfTheIntroduction() throws {
    let store = TestDefaults(), (app, window) = try openIntroduction(store)
    window.progress.step = .access
    #expect(app.applicationShouldTerminate(NSApp) == .terminateNow)
    // AppKit does this next.
    window.close()
    #expect(Onboarding.pending(in: store) == .access)
}

@Test @MainActor func noWindowOpensAtLoginOrForAService() {
    let launch = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEOpenApplication),
                                        targetDescriptor: nil, returnID: 0, transactionID: 0)
    #expect(!AppDelegate.isQuiet(launch) && !AppDelegate.isQuiet(nil))
    for reason in [keyAELaunchedAsLogInItem, keyAELaunchedAsServiceItem] {
        launch.setParam(NSAppleEventDescriptor(typeCode: reason), forKeyword: keyAEPropData)
        #expect(AppDelegate.isQuiet(launch), "\(reason)")
    }
}

/// It stays closed when macOS starts parry at login or just to read a text from the Services menu.
@Test @MainActor func theIntroductionWaitsUntilSomeoneOpensTheApp() {
    _ = NSApplication.shared
    let store = TestDefaults(), app = AppDelegate(reader: Reader(store: store, checkAccess: { _ in false }), store: store)
    #expect(!app.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false))
    #expect(app.onboarding?.progress.step == .voice && app.settings == nil)
    app.onboarding?.close()
}

@Test @MainActor func problemsLeadToAStepOfTheOpenIntroduction() throws {
    let store = TestDefaults(), (app, window) = try openIntroduction(store)
    #expect(window.isVisible && window.progress.step == .voice)
    for (action, step) in [("showShortcutSettings", Onboarding.Step.practice), ("showPermissions", .access)] {
        app.perform(Selector((action)))
        #expect(app.onboarding === window && app.settings == nil && window.progress.step == step)
    }
    // Opening the app again brings the same step to the front.
    #expect(!app.applicationShouldHandleReopen(NSApp, hasVisibleWindows: true))
    #expect(app.onboarding === window && window.progress.step == .access)
    window.performClose(nil)
    #expect(app.onboarding == nil && !window.isVisible)
    #expect(Onboarding.pending(in: store) == nil)
}

@Test @MainActor func settingsAndTheIntroductionReplaceEachOther() async throws {
    let store = TestDefaults(), (app, window) = try openIntroduction(store)
    defer { NSWindow.removeFrame(usingName: "parrySettings") }
    #expect(try await eventually { app.reader.sampleView?.window === window })
    app.reader.refreshVoices()
    app.navigation.choosingVoice = true
    #expect(try await eventually { window.childWindows?.isEmpty == false })
    app.perform(Selector(("showSettings")))
    let settings = try #require(app.settings)
    #expect(settings.isVisible && app.onboarding == nil && !window.isVisible)
    #expect(!app.navigation.choosingVoice && app.navigation.findTarget == .findSettings)
    #expect(Onboarding.pending(in: store) == nil)
    // The search field has the keyboard focus.
    #expect(try await eventually { settings.firstResponder is NSText })

    app.showOnboarding()
    let next = try #require(app.onboarding)
    #expect(next.isVisible && app.settings == nil && !settings.isVisible)
    #expect(try await eventually { app.reader.sampleView?.window === next })
    next.close()
    #expect(app.onboarding == nil)
}

@MainActor private func introduction(_ reader: Reader, _ store: TestDefaults, at step: Onboarding.Step = .voice) -> OnboardingWindow {
    _ = NSApplication.shared
    let progress = Onboarding(reader: reader, store: store)
    progress.step = step
    let window = OnboardingWindow(progress, navigation: Navigation(), reader: reader)
    window.alphaValue = 0
    window.orderFrontRegardless()
    return window
}

/// Nobody clicks or activates the window here.
@Test @MainActor func accessGivenInSystemSettingsShowsUpByItself() async throws {
    var isAllowed = false
    let store = TestDefaults(), reader = Reader(store: store, checkAccess: { _ in isAllowed })
    let window = introduction(reader, store, at: .access)
    defer { window.close() }
    try await Task.sleep(for: .milliseconds(200))
    #expect(!reader.allowed(.access))
    isAllowed = true
    #expect(try await eventually { reader.allowed(.access) })
}

@Test(.enabled(if: hasAudioOutput)) @MainActor func onlyATryThatWasHeardInTheLastStepWorks() async throws {
    let helper = try FakeHelper.silent(seconds: 1)
    let store = TestDefaults()
    let reader = Reader(store: store, checkAccess: { _ in false }, speech: SpeechEngine(files: helper.files))
    reader.preferences.provider = .kokoro
    reader.refreshVoices()
    let window = introduction(reader, store), progress = window.progress
    defer {
        window.close()
        reader.stop()
        helper.remove()
    }
    func sample(after old: SampleText? = nil) async throws -> SampleText {
        try #require(try await eventually { reader.sampleView?.window === window && reader.sampleView !== old })
        return try #require(reader.sampleView)
    }
    let first = try await sample()
    reader.preview()
    #expect(try await eventually { reader.previewRange != nil })
    #expect(!progress.worked)
    // Continuing stops the voice of the step before.
    progress.step = .practice
    #expect(reader.active == nil)
    let text = try await sample(after: first)
    func press(_ word: NSRange) {
        text.setSelectedRange(word)
        reader.toggle(at: .zero, local: true)
    }
    let word = NSRange(location: 0, length: 3)
    press(word)
    #expect(reader.active == .shortcut && !progress.worked)
    #expect(try await eventually { progress.worked })
    #expect(reader.previewRange == word)
    #expect(try await eventually { reader.active == nil })
    #expect(progress.worked)

    // A new try, a reading in another app and one that finds nothing
    press(word)
    #expect(reader.active == .shortcut && !progress.worked)
    reader.stop()
    #expect(!progress.worked)
    press(word)
    #expect(try await eventually { progress.worked && reader.active == nil })
    reader.lookup(for: .shortcut) { .unavailable }
    #expect(!progress.worked)
    #expect(try await eventually { reader.active == nil && reader.notice.text == L("empty") })
    #expect(!progress.worked)

    // A pause keeps a hover reading, so it isn't a new try.
    let height = try #require(NSScreen.screens.first).frame.height, place = text.accessibilityFrame(for: word)
    reader.preferences.delay = 0.05
    reader.preferences.hover = true
    text.setSelectedRange(NSRange(location: 0, length: 0))
    reader.sampleMoved(to: CGPoint(x: place.midX, y: height - place.midY))
    #expect(try await eventually { progress.worked && reader.active == .hover })
    reader.togglePause()
    #expect(reader.active == .shortcut && progress.worked)
    reader.preferences.hover = false
    reader.stop()

    // Another voice deserves another try.
    press(word)
    #expect(try await eventually { progress.worked })
    progress.step = .voice
    #expect(!progress.worked)
    _ = try await sample(after: text)
    progress.step = .practice
    #expect(!progress.worked)
}

@Test @MainActor func returnContinuesWhileTheSampleHasTheFocus() async throws {
    let store = TestDefaults(), reader = Reader(store: store, checkAccess: { _ in false })
    let window = introduction(reader, store)
    defer { window.close() }
    try #require(try await eventually { reader.sampleView?.window === window })
    let sample = try #require(reader.sampleView)
    #expect(window.makeFirstResponder(sample))
    sample.keyDown(with: try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)))
    #expect(try await eventually { window.progress.step == .access })
}
