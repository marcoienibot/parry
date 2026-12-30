import ApplicationServices
import Foundation
import Testing
@testable import ParryCore

private let focus = ChromeCapture(pid: 17, need: .focus)
private let document = ChromeCapture(pid: 17, need: .document)
private let positions = ChromeCapture(pid: 17, need: .positions)
private let element = ChromeCapture(pid: 17, need: .element)

@Test func chromeReadsTheSelectionBeforeRequestingPositions() async {
    let selection = Passage(text: "First", isSelection: true)
    for target in [focus, document] {
        var requests = [ChromeCapture]()
        let result = await CaptureWorker().accessibility(read: { previous in
            if let previous {
                #expect(previous == target)
                return .complete(.found(selection))
            }
            return .pending(target)
        }, request: { requests.append($0); return .success }, wait: { _ in })
        guard case .found(selection) = result else { Issue.record("Lost the selection"); return }
        #expect(requests == [target])
    }
}

@Test func chromeIsAskedForThePositionsOfASelection() async {
    // An app itself has no text, so it has no position for it either.
    let app = AXUIElementCreateApplication(getpid())
    var requests = [ChromeCapture]()
    for (isSelection, isBrowser) in [(true, false), (false, true), (true, true)] {
        #expect(requests.isEmpty)
        var passage = Passage(text: "First", isSelection: isSelection)
        await ChromeCapture.requestPositions(of: passage, isBrowser: { _ in isBrowser }, request: { requests.append($0) })
        passage.sources = [TextSource(element: app, text: "First", location: 0, start: 0)]
        await ChromeCapture.requestPositions(of: passage, isBrowser: { _ in isBrowser }, request: { requests.append($0) })
    }
    #expect(requests == [ChromeCapture(pid: getpid(), need: .positions)])
    // An editor may only share the selected text.
    var editor = Passage(text: "First", isSelection: true)
    editor.sources = [TextSource(element: app, text: "First", location: 0, start: 0, attribute: kAXSelectedTextAttribute)]
    await ChromeCapture.requestPositions(of: editor, isBrowser: { _ in true }, request: { requests.append($0) })
    #expect(requests.count == 2)
    // The question of a collapsible answer never has a position, but the answer does.
    var passage = Passage(text: "Why?")
    passage.sources = [TextSource(element: app, text: "Why?", location: 0, start: 0, attribute: kAXTitleAttribute)]
    await ChromeCapture.requestPositions(of: passage, isBrowser: { _ in true }, request: { requests.append($0) })
    #expect(requests.count == 2)
    passage.sources.append(TextSource(element: app, text: "Because.", location: 0, start: 6))
    await ChromeCapture.requestPositions(of: passage, isBrowser: { _ in true }, request: { requests.append($0) })
    #expect(requests.count == 3)
}

/// Stopping and starting again while there's no highlight yet must not make it wait longer.
@Test func chromeIsAskedOnceForThePositionsOfASelectionReadAgain() async {
    let worker = CaptureWorker(), start = ContinuousClock.now
    var asked = [Int]()
    for time in [0, 500, 1500, 3400, 3600] {
        await worker.requestPositions(positions, request: { _ in
            asked.append(time)
            return asked.count == 1 ? .cannotComplete : .notImplemented
        }, now: start + .milliseconds(time))
    }
    // The first request got lost, and after three seconds Chrome had its time.
    #expect(asked == [0, 500, 3600])
    // Pointing at a text waits for the same request.
    var time = start + .seconds(4)
    _ = await worker.accessibility(read: { _ in .pending(positions) }, request: { _ in Issue.record("Asked again"); return .success }, now: { time }, wait: { time += $0 })
    #expect(time == start + .milliseconds(7600))
}

@Test func chromeCannotFallThroughToOCRWithUnknownFocus() async {
    var requests = [ChromeCapture]()
    let result = await CaptureWorker().accessibility(read: { _ in .pending(focus) }, request: {
        requests.append($0)
        return .success
    }, wait: { _ in })
    guard case .blocked = result else { Issue.record("Cannot rule out a protected selection"); return }
    #expect(requests == [focus])
}

@Test func chromeWaitsForThePointedRowWithoutResettingTheBrowserTimer() async {
    let start = ContinuousClock.now
    var time = start
    var requests = [ChromeCapture]()
    let row = Passage(text: "Second row.")
    let result = await CaptureWorker().accessibility(read: { previous in
        guard let previous else { return .pending(document) }
        if previous == document { return .pending(positions) }
        #expect(previous == positions)
        if time - start < .milliseconds(2300) { return .pending(positions) }
        return .complete(.found(row))
    }, request: { requests.append($0); return .success }, now: { time }, wait: { time += $0 })
    guard case .found(row) = result else { Issue.record("Lost the pointed row"); return }
    #expect(requests == [document, positions])
    #expect(time - start < .seconds(3))
}

@Test func chromeIsAskedOnceMoreForTheElementUnderThePointer() async {
    let row = Passage(text: "First row.")
    for misses in 1...2 {
        var attempts = 0
        var elapsed = Duration.zero
        let result = await CaptureWorker().accessibility(read: { _ in
            attempts += 1
            return attempts > misses ? .complete(.found(row)) : .pending(element)
        }, request: { _ in Issue.record("Nothing to turn on"); return .failure }, wait: { elapsed += $0 })
        switch (misses, result) {
        case (1, .found(row)), (2, .unavailable): break
        default: Issue.record("Expected the row, or an ordinary miss after the second answer")
        }
        // A blank margin should not hold up the message or OCR.
        #expect(attempts == 2 && elapsed < .milliseconds(200))
    }
}

@Test func chromeCanTakeAFewSecondsToPrepareAPage() async {
    let row = Passage(text: "First row.")
    for target in [focus, document] {
        var requests = [ChromeCapture]()
        var elapsed = Duration.zero
        let result = await CaptureWorker().accessibility(read: { _ in
            elapsed < .milliseconds(2500) ? .pending(target) : .complete(.found(row))
        }, request: { requests.append($0); return .success }, wait: { elapsed += $0 })
        guard case .found(row) = result else { Issue.record("Gave up on a large page"); return }
        #expect(requests == [target])
    }
}

@Test func chromeCanBeTooBusyForTheRequest() async {
    let row = Passage(text: "First row.")
    for target in [focus, document] {
        var requests = 0
        let result = await CaptureWorker().accessibility(read: { previous in
            previous == nil ? .pending(target) : .complete(.found(row))
        }, request: { _ in requests += 1; return .cannotComplete }, wait: { _ in })
        guard case .found(row) = result else { Issue.record("Gave up on a busy Chrome"); return }
        #expect(requests == 1)
    }
}

@Test func chromeIsAskedForThePageAgainAfterARefusal() async {
    let row = Passage(text: "First row.")
    var answers: [CaptureAccessibility.Attempt] = [.complete(.pointAccessDenied), .pending(document), .complete(.found(row))]
    var statuses = [AXError.apiDisabled, .success]
    let result = await CaptureWorker().accessibility(read: { _ in answers.removeFirst() }, browser: { 17 },
                                                     request: { _ in statuses.removeFirst() }, wait: { _ in })
    guard case .found(row) = result else { Issue.record("Gave up after a refusal"); return }
    #expect(statuses.isEmpty)
}

@Test func chromeWaitsForPositionsOnEachPageButNotOnEveryHover() async {
    let worker = CaptureWorker()
    let row = Passage(text: "First row.")
    var birds = positions, boats = positions
    birds.page = URL(string: "https://example.com/birds")
    boats.page = URL(string: "https://example.com/boats")
    let start = ContinuousClock.now
    var time = start
    // The seconds since the first read, the page and how long it needs for positions, or nil if it never has any.
    let reads: [(at: Int, page: ChromeCapture, needs: Double?, waits: ClosedRange<Double>, requests: Int)] = [
        (0, birds, 2.05, 2.05...2.2, 1),
        (5, boats, 0.1, 0.1...0.2, 2),
        (10, boats, nil, 4...4, 3),
        (15, boats, nil, 0...0, 3),
        (16, birds, 0.1, 0.1...0.2, 4),
        (25, boats, nil, 4...4, 5)
    ]
    var requests = 0
    for read in reads {
        time = start + .seconds(read.at)
        let begin = time
        let result = await worker.accessibility(read: { _ in
            read.needs.map { time - begin >= .seconds($0) } == true ? .complete(.found(row)) : .pending(read.page)
        }, request: { _ in requests += 1; return .success }, now: { time }, wait: { time += $0 })
        switch result {
        case .found: #expect(read.needs != nil)
        case .unavailable: #expect(read.needs == nil)
        default: Issue.record("Expected the row or an ordinary miss")
        }
        #expect(read.waits.contains((time - begin) / .seconds(1)), "\(read.at): \(time - begin)")
        #expect(requests == read.requests)
    }
}

@Test func chromeIsAskedAgainWhenAReadOutlastsTheSharedRequest() async {
    let worker = CaptureWorker()
    let row = Passage(text: "First row.")
    let start = ContinuousClock.now
    var time = start, requests = 0
    _ = await worker.accessibility(read: { _ in .pending(positions) }, request: { _ in requests += 1; return .success },
                                   now: { time }, wait: { _ in throw CancellationError() })
    time = start + .milliseconds(2900)
    let result = await worker.accessibility(read: { previous in
        if previous == nil { time += .milliseconds(1130) }
        return time - start < .seconds(5) ? .pending(positions) : .complete(.found(row))
    }, request: { _ in requests += 1; return .success }, now: { time }, wait: { time += $0 })
    guard case .found(row) = result else { Issue.record("Gave up without a wait"); return }
    #expect(requests == 2)
}

@Test func cancelledChromeReadSharesItsActivationWithTheNextRequest() async {
    let worker = CaptureWorker()
    let start = ContinuousClock.now
    var requests = [ChromeCapture]()
    let initial = await worker.accessibility(read: { _ in .pending(positions) }, request: {
        requests.append($0)
        return .notImplemented
    }, now: { start }, wait: { _ in throw CancellationError() })
    guard case .blocked = initial else { Issue.record("A cancelled read must suppress OCR"); return }

    var time = start + .seconds(1)
    let retry = await worker.accessibility(read: { _ in .pending(positions) }, request: {
        requests.append($0)
        return .success
    }, now: { time }, wait: { time += $0 })
    guard case .unavailable = retry else { Issue.record("A clean timeout should allow OCR"); return }
    #expect(requests == [positions])
    #expect(time - start == .milliseconds(4000))
}

@Test func chromeStopsOnPermissionLossOrProtection() async {
    for pending in [document, positions] {
        for status in [AXError.apiDisabled, .cannotComplete, .invalidUIElement] where pending == positions || status != .cannotComplete {
            let result = await CaptureWorker().accessibility(read: { _ in .pending(pending) },
                request: { _ in status }, wait: { _ in Issue.record("Must stop immediately") })
            switch (status, result) {
            case (.apiDisabled, .pointAccessDenied), (.cannotComplete, .blocked), (.invalidUIElement, .blocked): break
            default: Issue.record("An AX error must not permit OCR")
            }
        }
        var attempts = 0
        let result = await CaptureWorker().accessibility(read: { previous in
            attempts += 1
            return previous == nil ? .pending(pending) : .complete(.blocked)
        }, request: { _ in .success }, wait: { _ in })
        guard case .blocked = result else { Issue.record("A protected retry must suppress OCR"); return }
        #expect(attempts == 2)
    }
}

@Test func regularCaptureResultsSkipChromeActivation() async {
    for result in [CaptureResult.blocked, .pointAccessDenied, .unavailable, .found(Passage(text: "Ready"))] {
        _ = await CaptureWorker().accessibility(read: { _ in .complete(result) }, request: { _ in
            Issue.record("Unexpected activation")
            return .failure
        }, wait: { _ in Issue.record("Unexpected delay") })
    }
    #expect(ChromeCapture.supports("com.google.Chrome"))
    #expect(!ChromeCapture.supports("com.google.Chrome.helper"))
    #expect(!ChromeCapture.supports("com.apple.Safari"))
    #expect(!ChromeCapture.supports(nil))
    // A refusal only passes for a browser that parry may read.
    for (bundle, allowed) in [("com.google.Chrome", true), ("com.google.Chrome", false), ("com.apple.Safari", true)] {
        #expect(ChromeCapture.mayRead(bundle, at: nil, checkAccess: { $0 != bundle || allowed }) == (allowed && bundle != "com.apple.Safari"))
    }
}

@Test func appsLikeChromeAreKnownByTheirClass() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let apps: [(id: String, principal: String?, file: String, attribute: String?)] = [
        ("com.brave.Browser", "BrowserCrApplication", "app/other.json", "AXEnhancedUserInterface"),
        ("com.brave.Browser.helper", nil, "app/other.json", nil),
        ("com.apple.Safari", "BrowserApplication", "app/other.json", nil),
        ("com.example.chat", "AtomApplication", "app/package.json", "AXManualAccessibility"),
        ("com.example.editor", "AtomApplication", "app/product.json", nil)
    ]
    for (id, principal, file, attribute) in apps {
        let app = folder.appendingPathComponent("\(id).app"), resource = app.appendingPathComponent("Contents/Resources/\(file)")
        try FileManager.default.createDirectory(at: resource.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: resource)
        let info = ["CFBundleIdentifier": id, "NSPrincipalClass": principal].compactMapValues(\.self)
        try PropertyListEncoder().encode(info).write(to: app.appendingPathComponent("Contents/Info.plist"))
        #expect(ChromeCapture.positionsAttribute(of: id, at: app, folders: [folder.path + "/"]) == attribute, "\(id)")
        // Hover doesn't tell an Electron app about a screen reader.
        ChromeCapture.$isHover.withValue(true) {
            let hovered = ChromeCapture.positionsAttribute(of: id, at: app, folders: [folder.path + "/"])
            #expect(hovered == (id == "com.example.chat" ? nil : attribute), "\(id)")
        }
        // This isn't an Applications folder.
        #expect(ChromeCapture.positionsAttribute(of: id, at: app) == nil, "\(id)")
    }
    // Chrome can be anywhere.
    #expect(ChromeCapture.positionsAttribute(of: "com.google.Chrome", at: folder) == "AXEnhancedUserInterface")
}

@Test func chromeStopsWaitingForAnEmptyDocument() async {
    var requests = [ChromeCapture]()
    var elapsed = Duration.zero
    let result = await CaptureWorker().accessibility(read: { _ in .pending(document) }, request: {
        requests.append($0)
        return .success
    }, wait: { elapsed += $0 })
    guard case .unavailable = result else { Issue.record("Expected an ordinary miss"); return }
    #expect(requests == [document])
    #expect(elapsed > .zero && elapsed < .seconds(4))
}

@Test func chromeOnlySharesPositionRequestsWithinOneProcess() async {
    let worker = CaptureWorker()
    let other = ChromeCapture(pid: 19, need: positions.need)
    var requests = [ChromeCapture]()
    var time = ContinuousClock.now
    for target in [positions, other, positions] {
        _ = await worker.accessibility(read: { _ in .pending(target) }, request: {
            requests.append($0)
            return .success
        }, now: { time }, wait: { _ in throw CancellationError() })
        time += .milliseconds(50)
    }
    #expect(requests == [positions, other])
}
