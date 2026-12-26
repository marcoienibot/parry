import ApplicationServices
import CoreGraphics
import CoreText
import Foundation
import Testing
import Vision
@testable import ParryCore

@Test func captureChecksTheProtectedContentAttributeAdvertisedByAppKit() {
    #expect(CaptureAccessibility.protectedContentAttribute == "AXContainsProtectedContent")
}

@Test func pointedReadingCrossesWrapsAndBlankLinesThroughTheEndOfTheElement() throws {
    let document = "🦜 before\n  one two\r\n\nthree four\nlast" as NSString
    let row = document.range(of: "  one ")
    let visible = NSRange(location: row.location, length: document.range(of: "last").location - row.location)
    let point = CGPoint(x: document.range(of: "one").location + 1, y: 1)
    let wrap = document.range(of: "three ")
    let passage = try #require(CaptureLayout.pointed(
        at: point, line: row, raw: document.substring(with: row), detail: .words,
        textFrom: document.substring(from:), visible: visible, lineAt: { NSLocationInRange($0, wrap) ? wrap : nil }
    ) { range in
        #expect(NSIntersectionRange(visible, range) == range)
        return CGRect(x: range.location, y: 0, width: range.length, height: 15)
    })
    #expect(!passage.isSelection)
    #expect(passage.text == "one two\r\n\nthree four\nlast")
    let text = passage.text as NSString
    #expect(passage.lines.map { text.substring(with: $0.range) } == ["one", "two", "three ", "four"])
    #expect(passage.words.map { text.substring(with: $0.range) } == ["one", "two", "three", "four"])
    #expect(passage.words.last?.rect.minX == CGFloat(document.range(of: "four").location))
    #expect(passage.lines.first?.rect.contains(point) == true)
}

@Test func pointedWordsTakePriorityEvenWhenTheHostReportsNothingVisible() throws {
    let document = "🦜 before\ngreen bird\nlast word" as NSString
    let row = document.range(of: "green bird\n")
    let firstRequests = ["green bird", "green", "bird"].map { document.range(of: $0) }
    for visible in [nil, NSRange(location: 0, length: 0)] {
        var requests = [NSRange]()
        var requestsAtLineLookup = [[NSRange]]()
        let passage = try #require(CaptureLayout.pointed(
            at: CGPoint(x: row.location, y: 1), line: row, raw: document.substring(with: row),
            detail: .words, textFrom: document.substring(from:), visible: visible, lineAt: { _ in
                requestsAtLineLookup.append(requests)
                return nil
            }
        ) { range in
            requests.append(range)
            return CGRect(x: range.location, y: 0, width: range.length, height: 15)
        })
        #expect(requestsAtLineLookup == (visible == nil ? [firstRequests] : []))
        let expected = visible == nil ? ["green", "bird", "last", "word"] : ["green", "bird"]
        #expect(passage.words.map { (passage.text as NSString).substring(with: $0.range) } == expected)
        #expect(requests.count == Set(requests).count)
    }
}

@Test func pointedWordsShareOneBudgetWithLaterLinesEvenWhenBoundsAreMissing() throws {
    let first = "bird bird\n"
    let text = first + String(repeating: "bird ", count: 600)
    let row = NSRange(location: 0, length: first.utf16.count)
    var attempts = 0
    let passage = try #require(CaptureLayout.pointed(
        at: .zero, line: row, raw: first, detail: .words, textFrom: { _ in text },
        visible: nil, lineAt: { _ in nil }
    ) { range in
        if range.length == 4 { attempts += 1; return nil }
        return CGRect(x: 0, y: 0, width: 80, height: 16)
    })
    #expect(passage.text == text)
    #expect(attempts > 2 && attempts <= 512)
}

@Test func pointedReadingVerifiesTheLineBeforeUsingTheRemainder() throws {
    let frame = CGRect(x: 20, y: 20, width: 40, height: 18)
    let row = NSRange(location: 5, length: 5)
    for suffix in [nil, "birdsong\nmore", "bird\nmore"] {
        var requests = 0
        func read(at point: CGPoint) -> Passage? {
            CaptureLayout.pointed(at: point, line: row, raw: "bird\n", detail: .none, textFrom: { start in
                requests += 1
                #expect(start == row.location)
                return suffix
            }, visible: nil, lineAt: { _ in
                Issue.record("Highlighting is off")
                return nil
            }) { range in
                #expect(range == NSRange(location: 5, length: 4))
                return frame
            }
        }
        #expect(read(at: .zero) == nil)
        #expect(requests == 0)
        let passage = try #require(read(at: CGPoint(x: frame.midX, y: frame.midY)))
        #expect(requests == 1)
        #expect(passage.text == (suffix == "bird\nmore" ? "bird\nmore" : "bird"))
        #expect(passage.lines.first?.rect == frame)
        #expect(passage.words.isEmpty)
    }
}

@Test func captureClipsSoftWrapsAndHardBreaksToTheSelection() {
    // The selection starts partway through one visual line and ends partway through another.
    let text = "one two three\r\nfour"
    let selection = NSRange(location: 12, length: text.utf16.count)
    let documentLines = [
        NSRange(location: 0, length: 20),   // selected part is "one two "
        NSRange(location: 20, length: 7),   // "three" followed by CRLF
        NSRange(location: 27, length: 15),  // "four" plus unselected text
    ]
    let passage = CaptureLayout.selection(text: text, range: selection, visible: nil) { index in
        documentLines.first { NSLocationInRange(index, $0) }
    } bounds: { range in
        CGRect(x: range.location, y: 0, width: range.length, height: 15)
    }
    #expect(passage.text == text)
    #expect(passage.isSelection)
    #expect(passage.lines.map { (text as NSString).substring(with: $0.range) } == ["one two ", "three", "four"])
    #expect(passage.lines.map(\.rect.minX) == [12, 20, 27])
    #expect(passage.lines.map(\.rect.width) == [8, 5, 4])
    #expect(passage.words.map(\.rect.minX) == [12, 16, 20, 27])
}

@Test func captureUsesUTF16OffsetsAndSkipsInvisibleGeometry() {
    let text = "🦜 one\nCafé bird\nthree"
    let range = NSRange(location: 17, length: text.utf16.count)
    let visible = NSRange(location: 24, length: 9)
    let passage = CaptureLayout.selection(text: text, range: range, visible: visible, lineAt: { _ in nil }) { range in
        #expect(NSIntersectionRange(visible, range) == range)
        return CGRect(x: range.location, y: 1, width: range.length, height: 18)
    }
    #expect(passage.text == text)
    #expect(passage.lines.map(\.range) == [NSRange(location: 7, length: 9)])
    #expect(passage.words.map(\.range) == [NSRange(location: 7, length: 4), NSRange(location: 12, length: 4)])
    #expect(passage.words.map(\.rect.minX) == [24, 29])
}

@Test func capturePreservesAnOffscreenSelectionWithoutMakingGeometryCalls() {
    let passage = CaptureLayout.selection(text: "hello", range: NSRange(location: 10, length: 5),
                                          visible: NSRange(location: 0, length: 4)) { _ in
        Issue.record("Offscreen range requested")
        return nil
    } bounds: { _ in
        Issue.record("Offscreen bounds requested")
        return nil
    }
    #expect(passage == Passage(text: "hello", isSelection: true))
}

@Test func capturePreservesOnlySelectedTextWhenDocumentOffsetsAreUnreliable() {
    let text = "one\ntwo"
    for range in [nil, NSRange(location: 77, length: 8)] {
        let passage = CaptureLayout.selection(text: text, range: range, visible: nil) { _ in
            Issue.record("The document range is unknown")
            return nil
        } bounds: { _ in
            Issue.record("The document bounds are unknown")
            return nil
        }
        #expect(passage == Passage(text: text, isSelection: true))
    }
}

@Test func captureLimitsGeometryWorkForLargeSelectionsWithoutTruncatingSpeech() {
    let text = String(repeating: "bird ", count: 10_000)
    let selection = NSRange(location: 0, length: text.utf16.count)
    var requests = 0
    let passage = CaptureLayout.selection(text: text, range: selection, visible: nil, lineAt: { _ in nil }) { _ in
        requests += 1
        return nil
    }
    #expect(passage.text == text)
    #expect(requests <= 513)
}

@Test func captureUsesLineGeometryWhenTheHostDoesNotExposeWordBounds() {
    let frame = CGRect(x: -200, y: 70, width: 125, height: 20)
    let passage = CaptureLayout.singleLine(text: "A label", start: 17, frame: frame) { _ in nil }
    #expect(passage.lines == [TextBox(range: NSRange(location: 0, length: 7), rect: frame)])
    #expect(passage.words.isEmpty)
    #expect(!passage.isSelection)
}

@Test func captureTranslatesVisionCoordinatesOnASecondaryDisplay() {
    let display = CGRect(x: -2400, y: -400, width: 2400, height: 1440)
    let crop = CaptureOCR.crop(around: CGPoint(x: -10, y: -390), on: display)
    #expect(crop == CGRect(x: -1800, y: -400, width: 1800, height: 112))
    let screen = CaptureOCR.screenRect(CGRect(x: 0.25, y: 0.5, width: 0.5, height: 0.25), in: crop)
    #expect(screen == CGRect(x: -1350, y: -372, width: 900, height: 28))
}

private func makeTextRaster() throws -> CGImage {
    let context = try #require(CGContext(data: nil, width: 1600, height: 224, bitsPerComponent: 8,
                                         bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    context.setFillColor(gray: 1, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 1600, height: 224))
    context.setFillColor(gray: 0, alpha: 1)
    let font = CTFontCreateWithName("Helvetica" as CFString, 48, nil)
    for (text, baseline) in [("First example", 155), ("Green parrot", 43)] {
        let line = NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
        ])
        context.textPosition = CGPoint(x: 60, y: baseline)
        CTLineDraw(CTLineCreateWithAttributedString(line), context)
    }
    return try #require(context.makeImage())
}

private func canRunVisionRasterTest() throws -> Bool {
    guard ProcessInfo.processInfo.environment["PARRY_TEST_PROBE_VISION"] == "1" else { return true }
    let image = try makeTextRaster()
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.automaticallyDetectsLanguage = true
    do {
        try VNImageRequestHandler(cgImage: image).perform([request])
    } catch {
        let failure = error as NSError
        print("Standalone Vision request failed: \(type(of: error)), \(failure.domain) code \(failure.code), \(error)")
        // GitHub-hosted xcode-27 returned this error on the standalone raster request.
        guard failure.domain == "TextRecognition.CRImageReaderError", failure.code == 9 else { throw error }
        return false
    }
    let recognizedText = request.results?.contains { $0.topCandidates(1).first?.string.isEmpty == false }
    try #require(recognizedText == true, "Standalone Vision request returned no text")
    return true
}

/// Exercise the real Vision model with a 2× raster. No app, file, display or
/// screen-recording permission is needed by the fixture.
@Test(.enabled(if: try canRunVisionRasterTest(),
               "The standalone Vision request in CI returned TextRecognition.CRImageReaderError code 9."))
func captureRecognizesOnlyThePointedLineAndItsWords() throws {
    let image = try makeTextRaster()
    let crop = CGRect(x: -800, y: 200, width: 800, height: 112)
    let point = CGPoint(x: -740, y: 282)
    let passage = try #require(CaptureOCR.read(image: image, in: crop, at: point))
    #expect(passage.text == "Green parrot")
    #expect(passage.lines.first?.rect.contains(point) == true)
    #expect(passage.words.map { (passage.text as NSString).substring(with: $0.range) } == ["Green", "parrot"])
    #expect(passage.words.first?.rect.contains(point) == true)
    #expect(passage.words.last?.rect.contains(point) == false)
    let dwell = try #require(CaptureOCR.read(image: image, in: crop, at: point, detail: .none))
    #expect(dwell.words.isEmpty)
    #expect(dwell.lines.first?.rect.contains(point) == true)
    #expect(CaptureOCR.read(image: image, in: crop, at: CGPoint(x: -100, y: 280)) == nil)
}

@Test func pointerPermissionDenialIsDistinctFromMissingTextAndTimeouts() throws {
    func hit(_ status: AXError) throws -> CaptureResult {
        try CaptureAccessibility.pointed(at: .zero, hit: nil, detail: .none, status: status)
    }
    guard case .pointAccessDenied = try hit(.apiDisabled) else {
        Issue.record("Denied pointer access must be reported before OCR")
        return
    }
    guard case .unavailable = try hit(.noValue) else {
        Issue.record("A missing element alone is not a permission denial")
        return
    }
    #expect(throws: (any Error).self) { try hit(.cannotComplete) }
    #expect(throws: (any Error).self) { try hit(.invalidUIElement) }
}

@Test func captureHonorsSelectionsProtectionAndDenialsOnEveryAttempt() async {
    let selection = Passage(text: "Only this", isSelection: true)
    for terminal in [CaptureResult.found(selection), .blocked, .pointAccessDenied] {
        for expectedAttempts in 1...3 {
            var attempts = 0
            let result = await CaptureWorker().read(allowOCR: true) {
                attempts += 1
                return attempts < expectedAttempts ? .unavailable : terminal
            } ocr: {
                Issue.record("A selection, protection failure or denial must prevent OCR")
                return nil
            }
            #expect(result == terminal)
            #expect(attempts == expectedAttempts)
        }
    }
}

@Test func captureUsesOCROnlyAfterACleanFinalMissAndWhenAllowed() async {
    let line = Passage(text: "In an image")
    let cases: [(misses: [CaptureResult], allowed: Bool, expected: CaptureResult)] = [
        ([.unavailable, .unavailable, .unavailable], true, .found(line)),
        ([.unavailable, .unavailable, .unavailable], false, .unavailable),
        ([.retryOnly, .retryOnly, .retryOnly], true, .blocked),
        ([.unavailable, .unavailable, .retryOnly], true, .blocked),
        ([.retryOnly, .retryOnly, .unavailable], true, .found(line)),
    ]
    for (misses, allowed, expected) in cases {
        var responses = misses.makeIterator()
        var calls = [String]()
        let result = await CaptureWorker().read(allowOCR: allowed) {
            calls.append("AX")
            return responses.next() ?? .blocked
        } ocr: {
            calls.append("OCR")
            return line
        }
        #expect(calls == (expected == .found(line) ? ["AX", "AX", "AX", "OCR"] : ["AX", "AX", "AX"]))
        #expect(result == expected)
    }
}

@Test(arguments: 1...3)
func cancellingACaptureAfterAMissStopsFurtherRetriesAndOCR(cancelAt: Int) async {
    let task = Task {
        var attempts = 0
        let result = await CaptureWorker().read(allowOCR: true) {
            attempts += 1
            if attempts == cancelAt { withUnsafeCurrentTask { $0?.cancel() } }
            return .unavailable
        } ocr: {
            Issue.record("Cancelled capture attempted OCR")
            return nil
        }
        #expect(attempts == cancelAt)
        #expect(result == .blocked)
    }
    await task.value
}

@Test func captureRequiresAccessibilityEvenWhenScreenCaptureIsAllowed() {
    // Only .unavailable may fall through to OCR. Missing general access
    // and failed selection/protection checks must take the .blocked path.
    guard case .blocked = CaptureAccessibility.read(at: .zero, detail: .none, trusted: false) else {
        Issue.record("Reading without Accessibility must not proceed to OCR")
        return
    }
    for error in [AXError.cannotComplete, .invalidUIElement, .apiDisabled, .failure] {
        #expect(throws: (any Error).self) { try CaptureAccessibility.check(error) }
    }
    for status in [AXError.success, .attributeUnsupported, .noValue, .notImplemented] {
        #expect(throws: Never.self) { try CaptureAccessibility.check(status) }
    }
}

@Test func captureNeverReadsAnEntireSoftWrappedLabelBasedOnHeight() {
    let text = "first line second line"
    for height in [24, 32, 48] {
        let frame = CGRect(x: 0, y: 0, width: 75, height: height)
        for first in [nil, NSRange(location: 0, length: 11)] {
            let passage = CaptureLayout.label(text: text, frame: frame, firstLine: first, detail: .words) { _ in
                Issue.record("Wrapped labels must defer to OCR")
                return nil
            }
            #expect(passage == nil)
        }
        let complete = NSRange(location: 0, length: text.utf16.count)
        let single = CaptureLayout.label(text: text, frame: frame, firstLine: complete, detail: .lines) { _ in nil }
        #expect(single?.text == text)
    }
}

@Test func captureSkipsUnneededGeometryButRetainsHoverFrameForDwell() {
    let text = "green parrot"
    let range = NSRange(location: 5, length: text.utf16.count)
    let frame = CGRect(x: 22, y: 70, width: 190, height: 22)
    for detail in [CaptureDetail.none, .lines] {
        var requests = [NSRange]()
        let selection = CaptureLayout.selection(text: text, range: range, visible: nil, detail: detail) { _ in
            #expect(detail == .lines)
            return range
        } bounds: { query in
            requests.append(query)
            return frame
        }
        #expect(selection.text == text)
        #expect(selection.words.isEmpty)
        #expect(requests == (detail == .none ? [] : [range]))
        #expect(selection.lines.count == (detail == .none ? 0 : 1))
        let hover = CaptureLayout.singleLine(text: text, start: 5, frame: frame, detail: detail) { _ in
            Issue.record("No word bounds should be requested")
            return nil
        }
        #expect(hover.words.isEmpty)
        #expect(hover.lines.first?.rect == frame)
    }
}
