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
        for status in [AXError.apiDisabled, .cannotComplete, .invalidUIElement] {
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
