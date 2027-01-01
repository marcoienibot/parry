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

private let startingAtWord: CaptureDetail = {
    var detail = CaptureDetail.words
    detail.startAtWord = true
    return detail
}()

@Test func pointedReadingCrossesWrapsAndBlankLinesThroughTheEndOfTheElement() throws {
    let document = "🦜 before\n  one two\r\n\nthree four\nlast" as NSString
    let row = document.range(of: "  one ")
    let point = CGPoint(x: document.range(of: "one").location + 1, y: 1)
    let passage = try #require(CaptureLayout.pointed(
        at: point, line: row, raw: document.substring(with: row), detail: .words,
        textFrom: document.substring(from:)
    ) { range in
        #expect(range == document.range(of: "one"), "Speech must not wait for the other lines")
        return CGRect(x: range.location, y: 0, width: range.length, height: 15)
    })
    #expect(!passage.isSelection)
    #expect(passage.text == "one two\r\n\nthree four\nlast")
    #expect(passage.lines.map(\.range) == [NSRange(location: 0, length: 3)])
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

@Test func startingAtAWordOnlyMeasuresThePointedLine() throws {
    let document = "🦜 before\ngreen bird\nlast word" as NSString
    let row = document.range(of: "green bird\n")
    for (detail, expected) in [(startingAtWord, ["green bird", "green", "bird"]), (.words, ["green bird"])] {
        var requests = [NSRange]()
        let passage = try #require(CaptureLayout.pointed(
            at: CGPoint(x: row.location, y: 1), line: row, raw: document.substring(with: row),
            detail: detail, textFrom: document.substring(from:)
        ) { range in
            requests.append(range)
            return CGRect(x: range.location, y: 0, width: range.length, height: 15)
        })
        #expect(requests == expected.map { document.range(of: $0) })
        #expect(passage.words.map { (passage.text as NSString).substring(with: $0.range) } == Array(expected.dropFirst()))
        #expect(passage.text == "green bird\nlast word")
    }
}

@Test func startingAtAWordRebasesUTF16OffsetsAndRetainsTheLine() throws {
    let document = "Before\n   🦜 green café bird\r\n\nnext line" as NSString
    let row = document.range(of: "   🦜 green café bird\r\n")
    let point = CGPoint(x: document.range(of: "café").location + 2, y: 1)
    let captured = try #require(CaptureLayout.pointed(
        at: point, line: row, raw: document.substring(with: row), detail: startingAtWord,
        textFrom: document.substring(from:)
    ) { range in
        CGRect(x: range.location, y: NSLocationInRange(range.location, row) ? 0 : 20, width: range.length, height: 15)
    })
    let passage = captured.startingAtPointedWord()
    #expect(passage.text == "café bird\r\n\nnext line")
    let text = passage.text as NSString
    #expect(passage.lines.map { text.substring(with: $0.range) } == ["café bird"])
    #expect(passage.words.map { text.substring(with: $0.range) } == ["café", "bird"])
    #expect(passage.words.first?.rect.contains(point) == true)
    #expect(passage.lines.map(\.rect) == captured.lines.map(\.rect))
    let gap = captured.locatingWord(under: CGPoint(x: point.x - 3, y: 1))
    #expect(gap.startingAtPointedWord().text == "green café bird\r\n\nnext line")
    let noWords = Passage(text: captured.text, lines: captured.lines)
    #expect(noWords.locatingWord(under: point).startingAtPointedWord() == noWords)
    // The space in a number isn't a reference mark.
    let price = Passage(text: "It costs 1\u{A0}000 euros", lines: [TextBox(range: NSRange(location: 0, length: 20), rect: .zero)])
    for index in [10, 12] {
        #expect(price.locatingWord(under: point, fallback: index).startingAtPointedWord().text == "1\u{A0}000 euros")
    }
}

@Test(arguments: [false, true]) func aGapStartsAtTheWordBeforeIt(isRightToLeft: Bool) {
    let text = "One blue bird." as NSString
    func box(_ range: NSRange) -> TextBox {
        TextBox(range: range, rect: CGRect(x: isRightToLeft ? text.length - NSMaxRange(range) : range.location, y: 0, width: range.length, height: 15))
    }
    let passage = Passage(text: text as String, words: ["One", "blue", "bird"].map { box(text.range(of: $0)) },
                          lines: [box(NSRange(location: 0, length: text.length))])
    for (character, expected) in [(3, "One blue bird."), (8, "blue bird."), (13, "bird.")] {
        let point = CGPoint(x: box(NSRange(location: character, length: 1)).rect.midX, y: 5)
        for fallback in [nil, 0, character] {
            #expect(passage.locatingWord(under: point, fallback: fallback).startingAtPointedWord().text == expected)
        }
    }
}

/// The words appear from the left as “אתמול the quick brown fox אמר”, and “brown” has no box. 0 is what Chrome always answers.
@Test(arguments: [(9.5, 0, "the"), (9.5, 7, "the"), (21.5, 16, "brown"), (25.5, 0, "אמר")])
func aGapInAMixedLineStartsAtTheNearestWord(x: Double, character: Int, expected: String) {
    let text = "אמר the quick brown fox אתמול" as NSString
    let words = [("אמר", 26), ("the", 6), ("quick", 10), ("fox", 22), ("אתמול", 0)].map { word, x in
        TextBox(range: text.range(of: word), rect: CGRect(x: x, y: 0, width: word.utf16.count, height: 15))
    }
    let line = TextBox(range: NSRange(location: 0, length: text.length), rect: CGRect(x: 0, y: 0, width: 29, height: 15))
    let passage = Passage(text: text as String, words: words, lines: [line])
    #expect(passage.locatingWord(under: CGPoint(x: x, y: 5), fallback: character).startingAtPointedWord().text.hasPrefix(expected))
}

/// The same words in the order of the text and as they appear from the left
@Test(arguments: [("אמר the quick fox אתמול", "אתמול the quick fox אמר"), ("the quick חום שועל jumps", "the quick שועל חום jumps")])
func aGapInAMixedLineStartsAtTheFirstOfItsTwoWords(text: String, row: String) {
    var words = [TextBox]()
    for word in row.split(separator: " ") {
        words.append(TextBox(range: (text as NSString).range(of: String(word)),
                             rect: CGRect(x: (words.last?.rect.maxX ?? -1) + 1, y: 0, width: CGFloat(word.utf16.count), height: 15)))
    }
    let line = TextBox(range: NSRange(location: 0, length: text.utf16.count), rect: CGRect(x: 0, y: 0, width: text.utf16.count, height: 15))
    let passage = Passage(text: text, words: words.sorted { $0.range.location < $1.range.location }, lines: [line])
    for (left, right) in zip(words, words.dropFirst()) {
        let start = passage.locatingWord(under: CGPoint(x: left.rect.maxX + 0.5, y: 5), fallback: 0).pointedCharacter
        #expect(start == min(left.range.location, right.range.location))
    }
}

@Test func aPointInTwoWordsStartsAtTheAppsAnswerOrTheFirstOne() {
    let words = [(0, 0), (2, 30), (4, 59)].map { TextBox(range: NSRange(location: $0, length: 2), rect: CGRect(x: $1, y: 0, width: 31, height: 15)) }
    let line = TextBox(range: NSRange(location: 0, length: 6), rect: CGRect(x: 0, y: 0, width: 90, height: 15))
    let passage = Passage(text: "今天天气很好", words: words, lines: [line])
    for (character, expected) in [(0, "天气很好"), (4, "很好")] {
        #expect(passage.locatingWord(under: CGPoint(x: 60, y: 5), fallback: character).startingAtPointedWord().text == expected)
    }
}

@Test func wordStartUsesTheNativeHitWhenTheHostOnlyReturnsLineBounds() throws {
    let text = "one bird"
    let point = CGPoint(x: 55, y: 10)
    var detail = CaptureDetail.lines
    detail.startAtWord = true
    let frame = CGRect(x: 0, y: 0, width: 80, height: 20)
    func read(character: Int, first: CGRect?, second: CGRect?) throws -> String {
        let captured = try #require(CaptureLayout.pointed(
            at: point, line: NSRange(location: 12, length: 8), raw: text, detail: detail, character: character,
            textFrom: { _ in nil }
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
    #expect(passage.locatingWord(under: CGPoint(x: 59, y: 30)).startingAtPointedWord().text == passage.text)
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
        let passage = CaptureLayout.singleLine(text: text, start: 0, frame: frame, detail: startingAtWord) { range in
            CGRect(x: range.location, y: 0, width: range.length, height: 20)
        }
        let point = CGPoint(x: (text as NSString).range(of: word).location, y: 10)
        let result = passage.locatingWord(under: point).startingAtPointedWord()
        #expect(result.text == expected)
        let pointed = result.words.first { $0.rect.contains(point) }
        #expect(pointed?.range == (expected as NSString).range(of: word))
    }
}

/// Some apps share the places of words, some the letter under the pointer, and Chrome says 0 for each one.
@Test func pointingAtASignStartsAtIt() throws {
    for (text, sign, expected) in [
        ("Costs $45 today", "$", "$45 today"), ("Low of −5 °C", "−", "−5 °C"), ("Lost -€42", "-", "-€42"), ("Lost -€42", "€", "-€42"),
        ("Only £9", "£", "£9"), ("About ¥900", "¥", "¥900"), ("Costs US$100 today", "$", "US$100 today"), ("🦜 $11–$24 left", "$2", "$24 left"),
        ("Call +39 now", "+", "+39 now"), ("See #swift", "#", "#swift"), ("Ask @parry", "@", "@parry"),
        ("He said “hello there”", "“", "“hello there”"), ("Some (small) birds", "(", "(small) birds"),
        // These aren't part of the next word.
        ("one – two", "–", "one – two"), ("one—two", "—", "one—two"), ("A well-known fact", "-", "well-known fact"), ("one • two", "•", "one • two"),
        ("$10–$20", "–", "$10–$20"), ("5% off", "%", "5% off"), ("Costs $45", " ", "Costs $45")
    ] {
        let index = (text as NSString).range(of: sign).location, frame = CGRect(x: 0, y: 0, width: text.utf16.count, height: 20)
        for (sharesWords, character) in [(true, nil), (true, 0), (true, index), (false, index)] {
            let passage = CaptureLayout.singleLine(text: text, start: 0, frame: frame, detail: startingAtWord) { range in
                sharesWords ? CGRect(x: range.location, y: 0, width: range.length, height: 20) : nil
            }
            let result = passage.locatingWord(under: CGPoint(x: Double(index) + 0.5, y: 10), fallback: character).startingAtPointedWord()
            #expect(result.text == expected, "\(sign) in \(text), \(sharesWords) \(character ?? -1)")
        }
    }
}

/// The first line appears as “נפוץ "machine learning" המונח”, with the first quotation mark on the right.
/// In the second one, the signs of the price are on both sides of it.
@Test(arguments: [
    ("המונח \"machine learning\" נפוץ", "machine learning", "learning", "learning\" נפוץ"),
    ("המונח \"machine learning\" נפוץ", "machine learning", "machine", "\"machine learning\" נפוץ"),
    ("המונח \"machine learning\" נפוץ", "machine learning", "\"", "\"machine learning\" נפוץ"),
    ("מחיר \"$45-65\" כאן", "$45-65", "65", "65\" כאן"), ("מחיר \"$45-65\" כאן", "$45-65", "45", "\"$45-65\" כאן"),
    ("מחיר \"$45-65\" כאן", "$45-65", "$", "\"$45-65\" כאן")
])
func pointingAtAQuoteInAHebrewLineStartsAtItsWord(text: String, quoted: String, word: String, expected: String) {
    let index = (text as NSString).range(of: word).location, run = (text as NSString).range(of: quoted), length = text.utf16.count
    func x(_ index: Int) -> Int { length - 1 - (NSLocationInRange(index, run) ? run.lowerBound + run.upperBound - 1 - index : index) }
    let passage = CaptureLayout.singleLine(text: text, start: 0, frame: CGRect(x: 0, y: 0, width: length, height: 20), detail: startingAtWord) { range in
        (range.lowerBound..<range.upperBound).reduce(.null) { $0.union(CGRect(x: x($1), y: 0, width: 1, height: 20)) }
    }
    for fallback in [nil, 0] {
        let point = CGPoint(x: Double(x(index)) + 0.5, y: 10)
        #expect(passage.locatingWord(under: point, fallback: fallback).startingAtPointedWord().text == expected)
    }
}

@Test func findingTheWordInAVeryLongLineIsLimitedWithoutTruncatingSpeech() throws {
    let text = String(repeating: "bird ", count: 10_000)
    var attempts = 0
    let passage = try #require(CaptureLayout.pointed(
        at: .zero, line: NSRange(location: 0, length: text.utf16.count), raw: text, detail: startingAtWord,
        textFrom: { _ in text }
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
            CaptureLayout.pointed(at: point, line: row, raw: "bird\n", detail: .lines, textFrom: { start in
                requests += 1
                #expect(start == row.location)
                return suffix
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

@Test func captureUsesLineGeometryWhenTheHostDoesNotExposeWordBounds() {
    let frame = CGRect(x: -200, y: 70, width: 125, height: 20)
    let passage = CaptureLayout.singleLine(text: "A label", start: 17, frame: frame, detail: startingAtWord) { _ in nil }
    #expect(passage.lines == [TextBox(range: NSRange(location: 0, length: 7), rect: frame)])
    #expect(passage.words.isEmpty)
    #expect(!passage.isSelection)
}

@Test func captureTranslatesVisionCoordinatesOnASecondaryDisplay() {
    let display = CGRect(x: -2400, y: -400, width: 2400, height: 1440)
    let crop = CaptureOCR.crop(around: CGPoint(x: -10, y: -390), in: display, on: display)
    #expect(crop == CGRect(x: -1800, y: -400, width: 1800, height: 400))
    let screen = CaptureOCR.screenRect(CGRect(x: 0.25, y: 0.5, width: 0.5, height: 0.25), in: crop)
    #expect(screen == CGRect(x: -1350, y: -300, width: 900, height: 100))
    // Only the window, and nothing far above the pointer
    let window = CGRect(x: -900, y: 100, width: 600, height: 300)
    #expect(CaptureOCR.crop(around: CGPoint(x: -880, y: 300), in: window, on: display) == CGRect(x: -900, y: 244, width: 600, height: 156))
    // Nothing beyond the edges of the display
    let low = CGRect(x: -200, y: 992, width: 900, height: 700)
    #expect(CaptureOCR.crop(around: CGPoint(x: -20, y: 1010), in: low, on: display) == CGRect(x: -200, y: 992, width: 200, height: 48))
}

@Test func captureTakesOnlyMenusFromTheScreen() {
    // A window or its popover, a panel, an alert, the menu bar, the popover of its item and an open menu
    #expect([0, 3, 8, 24, 25, 101].filter(CaptureOCR.isMenu) == [24, 101])
}

@Test func captureReadsOnThroughTheBlockOfAnImage() {
    let crop = CGRect(x: 0, y: 0, width: 1000, height: 400)
    func row(_ x: Int, _ y: Int, _ width: Int, _ height: Int = 16) -> CGRect { CGRect(x: x, y: y, width: width, height: height) }
    func read(_ boxes: [CGRect], from first: Int = 0) -> [Int] { CaptureOCR.block(from: first, in: boxes, crop: crop) }
    // A title over two columns, each with an indented or a short row
    let page = [row(300, 10, 200, 30), row(40, 60, 300), row(60, 80, 90), row(40, 110, 310), row(500, 60, 300), row(500, 81, 280), row(500, 111, 40)]
    #expect(read(page) == [0])
    #expect(read(page, from: 1) == [1, 2, 3])
    #expect(read(page, from: 2) == [2, 3])
    #expect(read(page, from: 5) == [5, 6])
    // A title that belongs to both columns, below other text
    #expect(read([row(40, 10, 300), row(40, 30, 760), row(40, 60, 300), row(500, 60, 300)]) == [0, 1])
    // The next block is far away, and the photo cuts the last row off.
    #expect(read([row(40, 10, 300), row(40, 30, 300), row(40, 90, 300)]) == [0, 1])
    #expect(read([row(40, 340, 300), row(40, 362, 300), row(40, 384, 300)]) == [0, 1])
    // Indented rows after the end of a short one, also from right to left
    #expect(read([row(40, 10, 8), row(76, 30, 300), row(76, 50, 200), row(40, 70, 8)]) == [0, 1, 2, 3])
    #expect(read([row(600, 10, 20), row(300, 30, 290), row(300, 50, 320)]) == [0, 1, 2])
    #expect(read([row(40, 10, 20), row(500, 30, 300)]) == [0])
}

private func makeTextRaster(width: Int = 1600, height: Int = 224, font name: String = "Helvetica", size: CGFloat = 48,
                            rows: [(String, Int)] = [("First example", 155), ("Green parrot", 43)]) throws -> CGImage {
    let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                         bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    context.setFillColor(gray: 1, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    context.setFillColor(gray: 0, alpha: 1)
    let font = CTFontCreateWithName(name as CFString, size, nil)
    for (text, baseline) in rows {
        let line = NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
        ])
        context.textPosition = CGPoint(x: 60, y: baseline)
        CTLineDraw(CTLineCreateWithAttributedString(line), context)
    }
    return try #require(context.makeImage())
}

func canRunVisionRasterTest() throws -> Bool {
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
func captureRecognizesThePointedLineAndTheNextOne() throws {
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
    var detail = CaptureDetail.lines
    detail.startAtWord = true
    let target = CGPoint(x: last.midX, y: last.midY)
    let word = try #require(CaptureOCR.read(image: image, in: crop, at: target, detail: detail)).startingAtPointedWord()
    #expect(word.text == "parrot")
    #expect(word.words.first?.range == NSRange(location: 0, length: 6))
    let dwell = try #require(CaptureOCR.read(image: image, in: crop, at: point, detail: .lines))
    #expect(dwell.words.isEmpty)
    #expect(dwell.lines.first?.rect.contains(point) == true)
    #expect(CaptureOCR.read(image: image, in: crop, at: CGPoint(x: -100, y: 280)) == nil)
    let both = try #require(CaptureOCR.read(image: image, in: crop, at: CGPoint(x: -740, y: 226)))
    #expect(both.text == "First example\nGreen parrot")
    #expect(both.lines.map(\.range) == [NSRange(location: 0, length: 13), NSRange(location: 14, length: 12)])
    #expect(both.lines.last?.rect == passage.lines.first?.rect)
    #expect(both.words.map { (both.text as NSString).substring(with: $0.range) } == ["First", "example", "Green", "parrot"])
    #expect(both.words.last?.rect == passage.words.last?.rect)
    #expect(CaptureOCR.read(image: image, in: crop, at: CGPoint(x: -740, y: 226), isControl: true)?.text == "First example")
}

@Test(.enabled(if: try canRunVisionRasterTest(),
               "The standalone Vision request in CI returned TextRecognition.CRImageReaderError code 9."))
func captureFindsSmallTextInALargePicture() throws {
    // 10 points on a 2× display, in a large and mostly empty window
    let rows = (0..<29).map { ("Row \($0) of the small print says that the green parrot sat on an old fence and watched the harbour wake up while small boats left one after another", 760 - $0 * 26) }
    let image = try makeTextRaster(width: 2800, height: 800, font: "Times New Roman", size: 20, rows: rows)
    let passage = try #require(CaptureOCR.read(image: image, in: CGRect(x: 0, y: 0, width: 1400, height: 400), at: CGPoint(x: 60, y: 43)))
    #expect(passage.lines.count > 3 && passage.text.hasPrefix("Row 2 of the small print"))
    #expect(passage.lines.first?.rect.contains(CGPoint(x: 60, y: 43)) == true)
}

@Test @MainActor func highlightOfAnImageStaysOffAWindowOverAnyPartOfIt() {
    var passage = Passage(text: "First")
    passage.window = 1
    let rect = CGRect(x: 100, y: 10, width: 200, height: 20)
    func isUncovered(from start: CGFloat, to end: CGFloat) -> Bool { passage.isUncovered(at: rect) { start...end ~= $0.x ? 2 : 1 } }
    #expect(isUncovered(from: 20, to: 99) && isUncovered(from: 301, to: 400))
    #expect(!isUncovered(from: 20, to: 120) && !isUncovered(from: 180, to: 220) && !isUncovered(from: 280, to: 400))
}

@Test func pointerPermissionDenialIsDistinctFromMissingTextAndTimeouts() throws {
    func hit(_ status: AXError) throws -> CaptureAccessibility.Attempt {
        try CaptureAccessibility.pointed(at: .zero, hit: nil, detail: .lines, status: status)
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
    guard case .complete(.blocked) = CaptureAccessibility.read(at: .zero, detail: .lines, trusted: false) else {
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
    let frame = CGRect(x: 22, y: 70, width: 190, height: 22)
    for detail in [CaptureDetail.lines, .words] {
        let hover = CaptureLayout.singleLine(text: text, start: 5, frame: frame, detail: detail) { _ in
            Issue.record("No word bounds should be requested")
            return nil
        }
        #expect(hover.words.isEmpty)
        #expect(hover.lines.first?.rect == frame)
    }
}
