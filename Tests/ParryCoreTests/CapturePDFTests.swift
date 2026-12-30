import AppKit
import PDFKit
import Testing
@testable import ParryCore

@MainActor private func pdf(permissions: Int? = nil, image: Bool = false, tagged: Bool = false, pages: Int = 2) throws -> PDFDocument {
    let data = NSMutableData(), consumer = try #require(CGDataConsumer(data: data))
    var box = CGRect(x: 0, y: 0, width: 480, height: 300)
    let context = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
    let font = try #require(NSFont(name: "Times New Roman", size: 14))
    func line(_ text: String, _ x: Int, _ y: Int) {
        (text as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: [.font: font])
    }
    for number in 1...pages {
        context.beginPDFPage(nil)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        if image {
            let scan = NSImage(size: box.size, flipped: false) { _ in line("A parrot sat on the fence", 20, 235); return true }
            context.draw(try #require(scan.cgImage(forProposedRect: nil, context: nil, hints: nil)), in: box)
        } else if tagged {
            let picture = NSImage(size: box.size, flipped: false) { rect in
                NSColor.lightGray.setFill()
                rect.fill()
                return true
            }
            let bitmap = try #require(picture.cgImage(forProposedRect: nil, context: nil, hints: nil))
            func tag(_ type: CGPDFTagType, _ body: () -> Void) {
                CGPDFContextBeginTag(context, type, [:] as CFDictionary)
                body()
                CGPDFContextEndTag(context)
            }
            tag(.document) {
                if number == 2 {
                    tag(.figure) { context.draw(bitmap, in: box) }
                    return
                }
                tag(.header1) { line("Bird company", 20, 260) }
                tag(.figure) { context.draw(bitmap, in: CGRect(x: 10, y: 210, width: 400, height: 35)) }
                tag(.list) { tag(.listItem) { tag(.listBody) { line("Parrots", 20, 220) } } }
                tag(.table) { tag(.tableRow) { tag(.tableDataCell) { line("Gulls", 20, 180) } } }
                tag(.header2) { line("Same heading", 20, 130) }
                tag(.header2) { line("Same heading", 20, 80) }
            }
        } else {
            line("Journal of Birds", 190, 270)
            line("A parrot sat on the fence", 20, 235)
            line("watching the company of gulls", 20, 217)
            line("fly away to the harbour.", 20, 199)
            line("It waited for the morn-", 20, 181)
            line("ing sun to rise.", 20, 163)
            line("Another column begins here.", 260, 235)
            line("Its second line ends here.", 260, 217)
            line("One bird [1] followed [2] us.", 20, 123)
            line("Keep this whole sentence.", 20, 105)
            line("Others took flight at dusk.", 20, 87)
            context.setURL(try #require(URL(string: "https://example.org")) as CFURL, for: CGRect(x: 76, y: 123, width: 15, height: 16))
            line("Name:                 Date:", 20, 55)
            line("Page \(number)", 215, 20)
        }
        NSGraphicsContext.restoreGraphicsState()
        context.endPDFPage()
    }
    context.closePDF()
    let document = try #require(PDFDocument(data: data as Data))
    guard let permissions else { return document }
    let protected = try #require(document.dataRepresentation(options: [PDFDocumentWriteOption.ownerPasswordOption: UUID().uuidString,
                                                                      PDFDocumentWriteOption.accessPermissionsOption: permissions]))
    return try #require(PDFDocument(data: protected))
}

@MainActor private func show(_ document: PDFDocument, scale: CGFloat = 1, mode: PDFDisplayMode = .singlePageContinuous) async throws -> (NSWindow, PDFView) {
    let view = PDFView(frame: CGRect(x: 0, y: 0, width: 510, height: 660))
    view.document = document
    view.displayMode = mode
    view.autoScales = false
    view.scaleFactor = scale
    let window = try await hittableWindow(view.frame.size, view, at: CGPoint(x: 20, y: 100))
    // PDFKit can share a page before its text has positions.
    if document.allowsContentAccessibility, document.page(at: 0)?.string?.isEmpty == false {
        let start = try point("company", in: view)
        #expect(try await eventually {
            var element = hit(start)
            while let current = element, current.role != kAXStaticTextRole {
                element = (current.value(kAXChildrenAttribute) as? [AXUIElement])?.first
            }
            return element?.frame != nil
        })
    }
    return (window, view)
}

@MainActor private func point(_ word: String, in view: PDFView, page index: Int = 0) throws -> CGPoint {
    let page = try #require(view.document?.page(at: index)), text = try #require(page.string)
    let selection = try #require(page.selection(for: (text as NSString).range(of: word)))
    let rect = view.convert(selection.bounds(for: page), from: page)
    let box = try #require(view.window?.convertToScreen(view.convert(rect, to: nil)))
    return CGPoint(x: box.midX, y: NSScreen.screens[0].frame.height - box.midY)
}

private func hit(_ point: CGPoint) -> AXUIElement? {
    var element: AXUIElement?
    AXUIElementCopyElementAtPosition(AXUIElementCreateApplication(getpid()), Float(point.x), Float(point.y), &element)
    return element
}

private func read(_ point: CGPoint) throws -> CaptureResult {
    var detail = CaptureDetail.words
    detail.startAtWord = true
    let element = try #require(hit(point))
    let result = try CaptureAccessibility.pointed(at: point, hit: element, detail: detail)
    guard case .complete(let capture) = result else { throw CaptureAccessibility.UnavailableElement() }
    return capture
}

private func selectedPDF(at point: CGPoint) throws -> Passage {
    let document = try #require(hit(point))
    guard case .found(let passage) = try CaptureAccessibility.selection(in: document, ignoringSelection: nil)
    else { throw CaptureAccessibility.UnavailableElement() }
    return passage
}

@Suite(.serialized, .onScreen) struct CapturePDFTests {
    @Test @MainActor func readsPDFColumnsAndPagesFromThePointedWord() async throws {
        let document = try pdf(), page = try #require(document.page(at: 0))
        // A scan between text pages ends the reading.
        let scan = try pdf(tagged: true)
        document.insert(try #require(scan.page(at: 1)), at: 2)
        document.insert(try #require(page.copy() as? PDFPage), at: 3)
        let field = PDFAnnotation(bounds: CGRect(x: 62, y: 54, width: 45, height: 17), forType: .widget, withProperties: nil)
        field.widgetFieldType = .text
        field.widgetStringValue = "private answer"
        page.addAnnotation(field)
        let note = PDFAnnotation(bounds: CGRect(x: 200, y: 90, width: 140, height: 20), forType: .freeText, withProperties: nil)
        note.contents = "private note"
        page.addAnnotation(note)
        let (window, view) = try await show(document, mode: .singlePage)
        defer { window.close() }
        let name = try point("Name", in: view), date = try point("Date", in: view)
        let fieldPoint = CGPoint(x: (name.x + date.x) / 2, y: name.y)
        let control = try await Task.detached { try read(fieldPoint) }.value
        guard case .blocked = control else { Issue.record("Read across a form field"); return }
        let start = try point("company", in: view), other = try point("second", in: view)
        let text = try #require(page.string), next = try #require(document.page(at: 1)?.string)
        let expected = (text as NSString).substring(from: (text as NSString).range(of: "company").location) + "\n\n" + next
        let result = try await Task.detached { try read(start) }.value
        guard case .found(let line) = result else { Issue.record("Missed the PDF"); return }
        #expect(line.text.hasPrefix("watching the company"))
        let passage = line.startingAtPointedWord()
        #expect(passage.text == expected.replacingOccurrences(of: "\nPage 1\n\nJournal of Birds\n", with: "\n\n")
            .replacingOccurrences(of: "\nPage 2", with: ""))
        #expect(passage.text.contains("morn-\ning"))
        #expect(!passage.text.contains("private"))
        let first = NSRange(location: 0, length: 7)
        #expect(await position(of: first, in: passage)?.contains(start) == true)
        let column = await position(of: (passage.text as NSString).range(of: "second"), in: passage, wholeLine: true)
        #expect(column?.contains(other) == true)
        #expect(column?.contains(start) == false)
        let second = try await Task.detached { try read(other) }.value
        guard case .found(let right) = second else { Issue.record("Missed the second column"); return }
        #expect(right.startingAtPointedWord().text.hasPrefix("second line ends here."))
        #expect(view.currentPage == page)

        let number = try point("Page 1", in: view)
        let numbered = try await Task.detached { try read(number) }.value
        guard case .found(let footer) = numbered else { Issue.record("Missed the page number"); return }
        #expect(footer.text.hasPrefix("Page 1\n\nA parrot"))
        #expect(await position(of: NSRange(location: 0, length: 4), in: footer)?.contains(number) == true)

        // The same word has exactly the same place on the next page.
        let later = (passage.text as NSString).range(of: "company", options: .backwards)
        #expect(await position(of: later, in: passage) == nil)
        view.go(to: try #require(document.page(at: 1)))
        #expect(await position(of: later, in: passage)?.contains(start) == true)
        #expect(await position(of: first, in: passage) == nil)
        let turned = try await Task.detached { try read(start) }.value
        guard case .found(let last) = turned else { Issue.record("Missed the visible page"); return }
        #expect(!last.text.contains("Page 1"))
        #expect(last.text.hasSuffix("Page 2"))
    }

    @Test @MainActor func readsPastTwentyThousandCharactersByShortcut() async throws {
        let document = try pdf(pages: 75), (window, view) = try await show(document, mode: .singlePage)
        defer { window.close() }
        let start = try point("company", in: view)
        try await Task.detached {
            let element = try #require(hit(start))
            // Exercise the length limits independently of the capture deadline.
            for hover in [false, true] {
                var detail = CaptureDetail.words
                detail.isHover = hover
                guard case .found(let passage) = CapturePDF.pointed(at: start, in: element, detail: detail)
                else { Issue.record("Missed the PDF"); return }
                let last = try #require(passage.sources.last?.pdfPage?.value("AXPageIndex") as? Int)
                #expect(hover ? last < 74 : last == 74)
            }
        }.value
    }

    @Test func skipsRunningLinesOnlyWhereThePagesAgree() {
        func joined(_ strings: [String], wrapped: [String]? = nil) -> String {
            let text = NSMutableString(capacity: 0)
            var pages = [Range<Int>](), sources = [TextSource]()
            let element = AXUIElementCreateApplication(getpid())
            for (i, page) in strings.enumerated() {
                if text.length > 0 { text.append("\n\n") }
                let start = text.length
                sources.append(TextSource(element: element, text: wrapped?[i] ?? page, location: 0, start: start))
                text.append(page)
                pages.append(start..<text.length)
            }
            let result = CapturePDF.join(text, pages: pages, from: 0, sources: &sources)
            #expect(sources.count == strings.count)
            for (page, source) in zip(wrapped ?? strings, sources) {
                #expect((page as NSString).substring(with: source.range) == source.text)
                #expect((result as NSString).substring(with: NSRange(source.spoken)) == source.text)
            }
            return result
        }
        let book = ["Wild Birds 98\nA 🦜 high-\n98", "99 Wings\nway crosses\n99", "Wild Birds 100\nthe town.\n100", "101 Wings\nNext.\n101"]
        #expect(joined(book) == "Wild Birds 98\nA 🦜 high-\nway crosses\nthe town.\n\nNext.")
        #expect(joined(["A.\niv", "B.\nv", "C.\nvi"]) == "A.\n\nB.\n\nC.")
        #expect(joined(["A\nJournal 1 / 12", "parrot.\nJournal 2 / 12"]) == "A\nparrot.")
        #expect(joined(["A\nPage 1 of 12", "parrot.\nPage 2 of 12"]) == "A\nparrot.")
        #expect(joined(["Birds of Rome\nA.", "Birds of Rome\nB.", "Birds of Rome\nC."]) == "Birds of Rome\nA.\n\nB.\n\nC.")
        let wrapped = ["On the way\nhome.\n1", "On the way\nback.\n2"]
        #expect(joined(["On the way home.\n1", "On the way back.\n2"], wrapped: wrapped) == "On the way\nhome.\n\nOn the way\nback.")
        #expect(joined(["A\n1", "B\n2"], wrapped: ["A 1", "B 2"]) == "A 1\n\nB 2")
        for pages in [["Figure 1\nA.\nExercise 3", "Figure 2\nB.\nExercise 4"], ["XVII\nA.", "XVIII\nB."],
                      ["Method Score\nA.\nRepeat this.", "Method Score\nB.\nRepeat this."],
                      ["Day\tCount\nA.\n2", "Day\tCount\nB.\n9"], ["1", "2"], ["1. Name a bird.\n5", "2. Name a bird.\n5"]] {
            #expect(joined(pages) == pages.joined(separator: "\n\n"))
        }
    }

    @Test @MainActor func readsTaggedTextAndStopsAtAnAmbiguousHeading() async throws {
        let document = try pdf(tagged: true), (window, view) = try await show(document)
        defer { window.close() }
        for word in ["company", "Parrots", "Gulls", "heading"] {
            let start = try point(word, in: view)
            let result = try await Task.detached { try read(start) }.value
            guard case .found(let line) = result else { Issue.record("Missed \(word)"); continue }
            let passage = line.startingAtPointedWord()
            if word == "heading" { #expect(passage.text == word) }
            else { #expect(passage.text.hasPrefix(word) && passage.text.contains("Same heading")) }
        }
        let label = try point("Parrots", in: view)
        let picture = CGPoint(x: label.x + 200, y: label.y)
        let result = try await Task.detached { try read(picture) }.value
        guard case .unavailable = result else { Issue.record("Blocked OCR on a picture"); return }
    }

    @Test(arguments: [(90, 1.2), (90, 0.24), (0, 0.24)])
    @MainActor func readsRotatedAndZoomedPDFText(rotation: Int, scale: Double) async throws {
        let document = try pdf()
        document.removePage(at: 1)
        document.page(at: 0)?.rotation = rotation
        let (window, view) = try await show(document, scale: scale)
        defer { window.close() }
        let start = try point("company", in: view)
        try await Task.detached {
            guard case .found(let line) = try read(start) else { Issue.record("Missed the rotated text"); return }
            let passage = line.startingAtPointedWord()
            #expect(passage.text.hasPrefix("company of gulls"))
            let word = NSRange(location: 0, length: 7)
            #expect(await position(of: word, in: passage)?.contains(start) == true)
            #expect(await position(of: word, in: passage, wholeLine: true)?.contains(start) == true)
        }.value
    }

    @Test @MainActor func leavesScansAndDocumentsWithoutSharedPagesForOCR() async throws {
        for scan in [true, false] {
            let document = try pdf(permissions: scan ? nil : 0, image: scan)
            #expect(document.allowsContentAccessibility == scan)
            let (window, _) = try await show(document)
            defer { window.close() }
            let box = window.frame
            let start = CGPoint(x: box.minX + 80, y: NSScreen.screens[0].frame.height - box.maxY + 60)
            let result = try await Task.detached { try read(start) }.value
            guard case .unavailable = result else { Issue.record("Unexpected PDF capture \(result)"); continue }
        }
    }

    @Test @MainActor func marksOnlyTheSelectedCopyOfPDFText() async throws {
        let document = try pdf(), (window, view) = try await show(document)
        defer { window.close() }
        let page = try #require(document.page(at: 1)), text = try #require(page.string) as NSString
        let range = text.range(of: "company").union(text.range(of: "second"))
        let selection = try #require(page.selection(for: range))
        view.setCurrentSelection(selection, animate: false)
        let start = try point("company", in: view, page: 1), end = try point("second", in: view, page: 1)
        let expected = try #require(selection.string)
        try await Task.detached {
            let passage = try selectedPDF(at: start)
            #expect(passage.text == expected)
            #expect(passage.sources.count == 2)
            let first = await position(of: NSRange(location: 0, length: 7), in: passage)
            #expect(first?.contains(start) == true)
            let last = await position(of: (passage.text as NSString).range(of: "second"), in: passage)
            #expect(last?.contains(end) == true)
        }.value
        let all = try #require(document.selectionForEntireDocument)
        view.setCurrentSelection(all, animate: false)
        let full = try await Task.detached { try selectedPDF(at: start) }.value
        #expect(full.text == all.string)
    }

    @Test @MainActor func readsDisjointPDFTextWithoutGuessingItsPlace() async throws {
        let document = try pdf(), (window, view) = try await show(document)
        defer { window.close() }
        let page = try #require(document.page(at: 0)), text = try #require(page.string) as NSString
        let selection = try #require(page.selection(for: text.range(of: "company")))
        selection.add(try #require(page.selection(for: text.range(of: "harbour"))))
        view.setCurrentSelection(selection, animate: false)
        let start = try point("company", in: view), expected = try #require(selection.string)
        try await Task.detached {
            let passage = try selectedPDF(at: start)
            #expect(passage.text == expected)
            #expect(passage.sources.isEmpty)
        }.value
    }

    @Test @MainActor func skipsOnlyTheAmbiguousPartsOfAPDFSelection() async throws {
        let document = try pdf(tagged: true), (window, view) = try await show(document)
        defer { window.close() }
        let page = try #require(document.page(at: 0)), text = try #require(page.string) as NSString
        let selection = try #require(page.selection(for: NSRange(location: 0, length: text.length)))
        view.setCurrentSelection(selection, animate: false)
        let start = try point("company", in: view), expected = try #require(selection.string)
        try await Task.detached {
            let passage = try selectedPDF(at: start)
            #expect(passage.text == expected)
            let first = await position(of: (expected as NSString).range(of: "company"), in: passage)
            #expect(first?.contains(start) == true)
            #expect(await position(of: (expected as NSString).range(of: "heading"), in: passage) == nil)
        }.value
    }
}
