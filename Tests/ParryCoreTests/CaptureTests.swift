import AppKit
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

@MainActor private func show(_ view: NSView) async throws -> (window: NSWindow, element: AXUIElement) {
    if !NSApplication.shared.isRunning { NSApp.finishLaunching() }
    let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.alphaValue = 0
    window.title = UUID().uuidString
    window.contentView = view
    window.orderFrontRegardless()
    let title = window.title
    let element = try await Task.detached {
        let windows = try #require(AXUIElementCreateApplication(getpid()).value(kAXWindowsAttribute) as? [AXUIElement])
        let target = try #require(windows.first { $0.value(kAXTitleAttribute) as? String == title })
        return try #require((target.value(kAXChildrenAttribute) as? [AXUIElement])?.first)
    }.value
    return (window, element)
}

@Test @MainActor func everyLetterFindsItsOwnLine() async throws {
    let view = NSTextView(frame: CGRect(x: 0, y: 0, width: 130, height: 400))
    view.font = .systemFont(ofSize: 15)
    view.string = "The 🦜 flew over the quiet harbor before sunrise.\r\n\nNobody on the boats noticed it."
    let (window, element) = try await show(view)
    defer { window.close() }

    // This also makes the view use TextKit 1, which has the wrong line for the first letter of each one.
    let text = view.string as NSString, layout = try #require(view.layoutManager)
    let rows = (0..<text.length).map { index in
        var glyphs = NSRange()
        layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: index), effectiveRange: &glyphs)
        return layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
    }
    #expect(await Task.detached { rows.indices.map(element.line) }.value == rows)

    let starts = Set(rows.map(\.location)).filter { NSMaxRange(rows[$0]) > $0 + 2 }.sorted()
    #expect(starts.count >= 5)
    let height = try #require(NSScreen.screens.first).frame.height
    var detail = CaptureDetail.lines
    detail.startAtWord = true
    for start in starts {
        let letter = view.accessibilityFrame(for: NSRange(location: start, length: 1))
        let point = CGPoint(x: letter.midX, y: height - letter.midY)
        let result = try await Task.detached { [detail] in
            try CaptureAccessibility.pointed(at: point, hit: element, detail: detail)
        }.value
        guard case .complete(.found(let passage)) = result else { Issue.record("Nothing found at \(start)"); continue }
        #expect(passage.startingAtPointedWord().text == text.substring(from: start))
        #expect(passage.lines.allSatisfy { $0.rect.height < letter.height * 1.5 }, "Each line has its own marker")
    }
}

@Test @MainActor func aViewWithoutLinesHasNoNextLine() async throws {
    final class View: NSView {
        override func isAccessibilityElement() -> Bool { true }
        override func accessibilityRole() -> NSAccessibility.Role? { .textArea }
        override func accessibilityLine(for index: Int) -> Int { NSNotFound }
        override func accessibilityRange(forLine line: Int) -> NSRange { NSRange() }
    }
    let (window, element) = try await show(View(frame: CGRect(x: 0, y: 0, width: 130, height: 40)))
    defer { window.close() }
    #expect(await Task.detached { element.line(at: 0) }.value == NSRange())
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

@Test func startingAtAWordRebasesUTF16OffsetsAndRetainsLaterLines() throws {
    let document = "Before\n   🦜 green café bird\r\n\nnext line" as NSString
    let row = document.range(of: "   🦜 green café bird\r\n")
    let point = CGPoint(x: document.range(of: "café").location + 2, y: 1)
    var detail = CaptureDetail.words
    detail.startAtWord = true
    let captured = try #require(CaptureLayout.pointed(
        at: point, line: row, raw: document.substring(with: row), detail: detail,
        textFrom: document.substring(from:), visible: nil, lineAt: { _ in nil }
    ) { range in
        CGRect(x: range.location, y: NSLocationInRange(range.location, row) ? 0 : 20, width: range.length, height: 15)
    })
    let passage = captured.startingAtPointedWord()
    #expect(passage.text == "café bird\r\n\nnext line")
    let text = passage.text as NSString
    #expect(passage.lines.map { text.substring(with: $0.range) } == ["café bird", "next line"])
    #expect(passage.words.map { text.substring(with: $0.range) } == ["café", "bird", "next", "line"])
    #expect(passage.words.first?.rect.contains(point) == true)
    #expect(passage.lines.map(\.rect) == captured.lines.map(\.rect))
    let gap = captured.locatingWord(under: CGPoint(x: point.x - 3, y: 1))
    #expect(gap.startingAtPointedWord().text == captured.text)
    let noWords = Passage(text: captured.text, lines: captured.lines)
    #expect(noWords.locatingWord(under: point).startingAtPointedWord() == noWords)
}

@Test func wordStartUsesTheNativeHitWhenTheHostOnlyReturnsLineBounds() throws {
    let text = "one bird"
    let point = CGPoint(x: 55, y: 10)
    var detail = CaptureDetail.none
    detail.startAtWord = true
    let frame = CGRect(x: 0, y: 0, width: 80, height: 20)
    func read(character: Int, first: CGRect?, second: CGRect?) throws -> String {
        let captured = try #require(CaptureLayout.pointed(
            at: point, line: NSRange(location: 12, length: 8), raw: text, detail: detail, character: character,
            textFrom: { _ in nil }, visible: nil, lineAt: { _ in nil }
        ) { range in
            if range.length == 8 { return frame }
            return range.location == 12 ? first : second
        })
        return captured.startingAtPointedWord().text
    }
    #expect(try read(character: 17, first: nil, second: nil) == "bird")
    #expect(try read(character: 17, first: frame, second: frame) == "bird")
    #expect(try read(character: 17, first: frame, second: nil) == "bird")
    // At the edge of a word the insertion point can be in the adjacent space.
    let bird = CGRect(x: 55, y: 0, width: 25, height: 20)
    #expect(try read(character: 15, first: nil, second: bird) == "bird")
}

@Test func wordStartToleratesVerticalRoundingAndIgnoresMultirowBounds() {
    let row = TextBox(range: NSRange(location: 0, length: 10), rect: CGRect(x: 0, y: 20, width: 100, height: 18))
    let wrap = TextBox(range: NSRange(location: 0, length: 1), rect: CGRect(x: 0, y: 0, width: 85, height: 38))
    let bird = TextBox(range: NSRange(location: 6, length: 4), rect: CGRect(x: 60, y: 20, width: 40, height: 18))
    let passage = Passage(text: "A red bird", words: [wrap, bird], lines: [row])
    for y in [18, 30, 40] {
        #expect(passage.locatingWord(under: CGPoint(x: 70, y: y)).startingAtPointedWord().text == "bird")
    }
    #expect(passage.locatingWord(under: CGPoint(x: 59, y: 30)).startingAtPointedWord() == passage)
}

@Test func wordStartKeepsAttachedSignsAtTokenBoundaries() {
    for (text, word, expected) in [
        ("🦜 costs $100 today", "100", "$100 today"), ("Low of -5 degrees", "5", "-5 degrees"),
        ("Temp −5°C", "5", "−5°C"), ("Lost -€42", "42", "-€42"), ("$12 each", "12", "$12 each"),
        ("Costs US$100 today", "100", "US$100 today"), ("Valor R$42", "42", "R$42"),
        ("Costs $10-$20 each", "20", "$20 each"), ("€10–€20", "20", "€20"),
        ("OTHER$42", "42", "42"), ("NOTUS$100", "100", "100"),
        ("A well-known fact", "known", "known fact"), ("Find x-5", "5", "5"), ("早安，朋友", "朋友", "朋友")
    ] {
        let frame = CGRect(x: 0, y: 0, width: text.utf16.count, height: 20)
        let passage = CaptureLayout.singleLine(text: text, start: 0, frame: frame) { range in
            CGRect(x: range.location, y: 0, width: range.length, height: 20)
        }
        let point = CGPoint(x: (text as NSString).range(of: word).location, y: 10)
        let result = passage.locatingWord(under: point).startingAtPointedWord()
        #expect(result.text == expected)
        let pointed = result.words.first { $0.rect.contains(point) }
        #expect(pointed?.range == (expected as NSString).range(of: word))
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
    let last = try #require(passage.words.last).rect
    var detail = CaptureDetail.none
    detail.startAtWord = true
    let target = CGPoint(x: last.midX, y: last.midY)
    let word = try #require(CaptureOCR.read(image: image, in: crop, at: target, detail: detail)).startingAtPointedWord()
    #expect(word.text == "parrot")
    #expect(word.words.first?.range == NSRange(location: 0, length: 6))
    let dwell = try #require(CaptureOCR.read(image: image, in: crop, at: point, detail: .none))
    #expect(dwell.words.isEmpty)
    #expect(dwell.lines.first?.rect.contains(point) == true)
    #expect(CaptureOCR.read(image: image, in: crop, at: CGPoint(x: -100, y: 280)) == nil)
}

@Test func pointerPermissionDenialIsDistinctFromMissingTextAndTimeouts() throws {
    func hit(_ status: AXError) throws -> CaptureAccessibility.Attempt {
        try CaptureAccessibility.pointed(at: .zero, hit: nil, detail: .none, status: status)
    }
    guard case .complete(.pointAccessDenied) = try hit(.apiDisabled) else {
        Issue.record("Denied pointer access must be reported before OCR")
        return
    }
    guard case .complete(.unavailable) = try hit(.noValue) else {
        Issue.record("A missing element alone is not a permission denial")
        return
    }
    #expect(throws: (any Error).self) { try hit(.cannotComplete) }
}

@Test func captureRequiresAccessibilityEvenWhenScreenCaptureIsAllowed() {
    // Only .unavailable may fall through to OCR. Missing general access
    // and failed selection/protection checks must take the .blocked path.
    guard case .complete(.blocked) = CaptureAccessibility.read(at: .zero, detail: .none, trusted: false) else {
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
