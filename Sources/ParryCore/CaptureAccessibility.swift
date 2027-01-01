import AppKit
import ApplicationServices
import Foundation

enum CaptureAccessibility {
    static let protectedContentAttribute = NSAccessibility.Attribute.containsProtectedContent.rawValue
    static let maximumDepth = 256
    /// When a lookup has to stop asking.
    @TaskLocal static var deadline: ContinuousClock.Instant?

    struct UnavailableElement: Error {}
    private struct NoAnswer: Error {}
    private struct AccessDenied: Error {}

    enum Attempt {
        case complete(CaptureResult)
        case pending(ChromeCapture)
    }

    static func read(at point: CGPoint?, detail: CaptureDetail, trusted: Bool,
                     previous: ChromeCapture? = nil, ignoringSelection: Int? = nil,
                     system: AXUIElement = AXUIElementCreateSystemWide(),
                     hitTest: (AXUIElement, Float, Float, UnsafeMutablePointer<AXUIElement?>) -> AXError = AXUIElementCopyElementAtPosition,
                     front: pid_t? = NSWorkspace.shared.frontmostApplication?.processIdentifier,
                     isBrowser: (pid_t) -> Bool = ChromeCapture.isBrowser) -> Attempt {
        guard trusted else { return .complete(.blocked) }
        // An unresponsive app should not stall subsequent shortcuts for six seconds.
        AXUIElementSetMessagingTimeout(system, 0.2)
        var hit: AXUIElement?
        let status = point.map { hitTest(system, Float($0.x), Float($0.y), &hit) } ?? .success
        var chrome: ChromeCapture
        do {
            let attempt = try checkedRead(at: point, hit: hit, status: status, detail: detail, previous: previous,
                                          ignoringSelection: ignoringSelection, system: system, isBrowser: isBrowser)
            guard case .pending(let target) = attempt else { return attempt }
            chrome = target
        } catch {
            // Chrome can be too busy to answer while it prepares a page.
            guard error is NoAnswer, let pid = previous?.pid ?? front, isBrowser(pid) else {
                // A timeout or stale element leaves selection/protection unknown.
                return .complete(error is AccessDenied ? .pointAccessDenied : .blocked)
            }
            chrome = ChromeCapture(pid: pid, need: .answer)
        }
        chrome.refused = status == .apiDisabled
        chrome.pointed = previous?.pointed ?? hit?.pid
        chrome.page = previous?.page ?? (try? ChromeCapture.page(in: ancestry(of: hit)))
        return .pending(chrome)
    }

    private static func checkedRead(at point: CGPoint?, hit: AXUIElement?, status: AXError, detail: CaptureDetail,
                                    previous: ChromeCapture?, ignoringSelection: Int?, system: AXUIElement,
                                    isBrowser: (pid_t) -> Bool) throws -> Attempt {
        // Another app, tab or window under the pointer must not be read. Until the hit confirms
        // that it's still the same one, the selection could belong to another page too.
        if let app = previous?.pointed {
            try check(status)
            guard let hit, hit.pid == app else { return .complete(.blocked) }
            if let page = previous?.page {
                let current = try ChromeCapture.page(in: ancestry(of: hit))
                if current == nil, hit.role == kAXScrollAreaRole { throw NoAnswer() }
                guard current == page else { return .complete(.blocked) }
            }
        }
        var focused = try system.element(kAXFocusedUIElementAttribute)
        if focused == nil, let app = try system.element(kAXFocusedApplicationAttribute) {
            focused = try app.element(kAXFocusedUIElementAttribute)
            // A cold Chrome tab may already have a selection even when the
            // pointer is over the toolbar or a different app. A chat app often stays in front without a window.
            var window: CFTypeRef?
            if focused == nil, let pid = app.pid, isBrowser(pid),
               AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &window) != .noValue {
                guard try !app.isProtected, previous?.need != .focus || previous?.pid == pid else { return .complete(.blocked) }
                return .pending(ChromeCapture(pid: pid, need: .focus))
            }
        }
        if let previous, previous.need == .focus, focused?.pid != previous.pid { return .complete(.blocked) }
        guard let focusPath = try unprotectedPath(from: focused) else { return .complete(.blocked) }
        // A page finds the words of a selection, also in its editors. Safari's editors can be a letter off.
        let page = focusPath.first { $0.role == "AXWebArea" }
        for element in [page].compactMap(\.self) + focusPath.filter({ $0 != page }) {
            guard !Task.isCancelled else { return .complete(.blocked) }
            guard let result = try selection(in: element, ignoringSelection: ignoringSelection) else { continue }
            // If Chrome's page only has the text, a focused editor can still have its place.
            if element == page, let editor = focusPath.first, editor != page, editor.pid.map(isBrowser) == true,
               case .found(let passage) = result, passage.sources.isEmpty,
               case .found(let same) = try? selection(in: editor, ignoringSelection: nil), same.text == passage.text { return .complete(.found(same)) }
            return .complete(result)
        }

        guard let point else { return .complete(.unavailable) }
        return try pointed(at: point, hit: hit, detail: detail, status: status, isBrowser: isBrowser)
    }

    static func pointed(at point: CGPoint, hit: AXUIElement?, detail: CaptureDetail, status: AXError = .success,
                        isBrowser: (pid_t) -> Bool = ChromeCapture.isBrowser) throws -> Attempt {
        // The window under the pointer can belong to a different app from the selection.
        do {
            try check(status)
            guard let hitPath = try unprotectedPath(from: hit) else { return .complete(.blocked) }
            guard !Task.isCancelled else { return .complete(.blocked) }
            // For a text field, Chrome always answers with an empty range at the first letter.
            let range = hit?.range(at: point)
            let character = range?.length == 0 && CapturePage.isField(hitPath) ? nil : range?.location
            if let page = CapturePage.read(path: hitPath, at: point, character: character, detail: detail) {
                return .complete(.found(page))
            }
            for element in hitPath {
                guard !Task.isCancelled else { return .complete(.blocked) }
                let index = element == hit ? character : element.range(at: point)?.location
                if let result = pointedText(in: element, at: point, character: index, detail: detail) {
                    return .complete(.found(result))
                }
            }
            let chrome = try ChromeCapture.missing(in: hitPath, at: point, isBrowser: isBrowser)
            // Some labels provide line ranges but lack hit testing or range bounds. Chrome can get those of a text field.
            if chrome?.need != .positions, let hit, let passage = label(in: hit, at: point, character: character, detail: detail) {
                return .complete(.found(passage))
            }
            if let chrome { return .pending(chrome) }
            return .complete(.unavailable)
        } catch is AccessDenied {
            return .complete(.pointAccessDenied)
        }
    }

    /// Whether the text of an image belongs to something to press, such as a button or a menu item. A picture can have an action too.
    static func isControl(at point: CGPoint) -> Bool {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.2)
        var hit: AXUIElement?, actions: CFArray?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit) == .success, let hit,
              AXUIElementCopyActionNames(hit, &actions) == .success else { return false }
        return (actions as? [String])?.contains(kAXPressAction) == true && hit.role != kAXImageRole
    }

    /// An element and its parents, or nil if one of them protects its content. Stops at a parent checked before.
    static func unprotectedPath(from element: AXUIElement?, upTo checked: Set<AXUIElement> = []) throws -> [AXUIElement]? {
        let path = try ancestry(of: element, upTo: checked)
        return try path.contains { try $0.isProtected } ? nil : path
    }

    static func ancestry(of element: AXUIElement?, upTo end: Set<AXUIElement> = []) throws -> [AXUIElement] {
        var path = [AXUIElement]()
        var seen = Set<AXUIElement>()
        var next = element
        // A web paragraph can be many groups below the document.
        while let current = next, !end.contains(current) {
            guard path.count < maximumDepth, seen.insert(current).inserted, !Task.isCancelled else {
                throw UnavailableElement()
            }
            path.append(current)
            next = try current.element(kAXParentAttribute)
        }
        return path
    }

    static func checkTime() throws {
        try Task.checkCancellation()
        if let deadline, deadline < .now { throw UnavailableElement() }
    }

    /// Optional attributes are routinely absent. Transport failures must
    /// propagate instead of being mistaken for an empty selection.
    static func check(_ status: AXError) throws {
        switch status {
        case .success, .attributeUnsupported, .parameterizedAttributeUnsupported, .noValue, .notImplemented:
            return
        case .apiDisabled:
            throw AccessDenied()
        case .cannotComplete, .invalidUIElement:
            throw NoAnswer()
        default:
            throw UnavailableElement()
        }
    }

    static func selection(in element: AXUIElement, ignoringSelection: Int?) throws -> CaptureResult? {
        let range = try element.selectedRange()
        var selected = try element.checkedValue(kAXSelectedTextAttribute) as? String, markers: AXTextMarkerRange?, field: AXUIElement?
        if let range, range.length > 0, selected?.isEmpty != false {
            selected = try element.string(in: range)
        }
        // Web selections can span multiple nodes with no single character
        // range. Ask the document for its selection, never the entire page.
        if selected?.isEmpty != false, (range?.length ?? 0) == 0,
           try element.checkedValue(kAXRoleAttribute) as? String == "AXWebArea",
           let value = try element.checkedValue("AXSelectedTextMarkerRange") {
            guard CFGetTypeID(value) == AXTextMarkerRangeGetTypeID() else { return .blocked }
            selected = try markerSelection(value as! AXTextMarkerRange) {
                let answer = try CapturePage.selected(value as! AXTextMarkerRange, in: element)
                (markers, field) = (answer.markers, answer.field)
                return answer.text
            }
        }
        guard let text = selected, !text.isEmpty else {
            return (range?.length ?? 0) > 0 ? .blocked : nil
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .blocked }
        // The selection still takes precedence over pointed text and OCR.
        if let ignoringSelection, text.hashValue == ignoringSelection { return .blocked }
        var passage = Passage(text: text, isSelection: true)
        // A browser may expose the selection without document offsets, or
        // normalize its line endings. Never infer offsets into adjacent text.
        if let range, range.length == text.utf16.count {
            passage.sources = [TextSource(element: element, text: text, location: range.location, start: 0,
                                          attribute: kAXSelectedTextAttribute)]
        }
        // Without any places, the text is enough.
        if element.role == "AXWebArea",
           var page = try? $deadline.withValue(.now + .milliseconds(750), operation: { try CapturePage.read(selection: text, markers: markers, after: field, in: element) }) {
            page.selectionHash = passage.selectionHash
            passage = page
        }
        try Task.checkCancellation()
        return .found(passage)
    }

    static func markerSelection(_ range: AXTextMarkerRange, text: () throws -> String?) throws -> String? {
        // A caret can have a marker range but no corresponding string.
        if CFEqual(AXTextMarkerRangeCopyStartMarker(range), AXTextMarkerRangeCopyEndMarker(range)) { return nil }
        guard let value = try text(), !value.isEmpty else { throw UnavailableElement() }
        return value
    }

    static func pointedText(in element: AXUIElement, at point: CGPoint, character: Int?, detail: CaptureDetail) -> Passage? {
        guard let character, let line = element.line(at: character), line.length > 0,
              let raw = try? element.string(in: line) else { return nil }
        return CaptureLayout.pointed(at: point, line: line, raw: raw, detail: detail, character: character, in: element,
                                     textFrom: element.text, bounds: element.bounds)
    }

    static func label(in element: AXUIElement, at point: CGPoint, character: Int?, detail: CaptureDetail) -> Passage? {
        guard let role = element.role,
              [kAXStaticTextRole, kAXTextFieldRole, kAXButtonRole, "AXLink"].contains(role),
              let frame = element.frame, frame.contains(point),
              let (text, attribute) = [kAXValueAttribute, kAXTitleAttribute].lazy
                  .compactMap({ key in (element.value(key) as? String).map { ($0, key) } }).first,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              text.rangeOfCharacter(from: .newlines) == nil else { return nil }
        var label = CaptureLayout.label(text: text, frame: frame, firstLine: element.line(at: 0),
                                        detail: detail, in: element, bounds: element.bounds)
        label?.sources[0].attribute = attribute
        return detail.startAtWord ? label?.locatingWord(under: point, fallback: character) : label
    }
}

/// Keep all document offsets local to this boundary. AX ranges refer to the
/// whole editor; the speech and highlighting engines use passage-relative ranges.
package enum CaptureLayout {
    static func label(text: String, frame: CGRect, firstLine: NSRange?, detail: CaptureDetail, in element: AXUIElement? = nil,
                      bounds: @escaping (NSRange) -> CGRect?) -> Passage? {
        // Even a short frame can fit two wrapped lines. Without a physical
        // line range there is no way to tell which part is under the pointer.
        guard firstLine == NSRange(location: 0, length: text.utf16.count) else { return nil }
        return singleLine(text: text, start: 0, frame: frame, detail: detail, in: element, bounds: bounds)
    }

    static func singleLine(text: String, start: Int, frame: CGRect, detail: CaptureDetail, in element: AXUIElement? = nil,
                           bounds: @escaping (NSRange) -> CGRect?) -> Passage {
        passage(text: text, start: start, line: TextBox(range: NSRange(location: 0, length: text.utf16.count), rect: frame),
                detail: detail, in: element, bounds: bounds)
    }

    package static func pointed(at point: CGPoint, line: NSRange, raw: String, detail: CaptureDetail,
                                character: Int? = nil, in element: AXUIElement? = nil,
                                textFrom: (Int) -> String?, bounds: @escaping (NSRange) -> CGRect?) -> Passage? {
        // A newline's bounds can stretch to the right edge of the editor. Verify
        // the hit against just the text before requesting the rest of the element.
        let content = (raw as NSString).rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines.inverted)
        guard raw.utf16.count <= line.length, content.location != NSNotFound else { return nil }
        let start = line.location + content.location
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let length = trimmed.utf16.count
        guard let frame = bounds(NSRange(location: start, length: length)),
              frame.insetBy(dx: -3, dy: -3).contains(point), !Task.isCancelled else { return nil }
        // Some hosts expose only a single line, or change while we're reading.
        let result: Passage
        if let text = textFrom(start), text.utf16.starts(with: raw.utf16.dropFirst(content.location)) {
            let first = TextBox(range: NSRange(location: 0, length: length), rect: frame)
            result = passage(text: text, start: start, line: first, detail: detail, in: element, bounds: bounds)
        } else {
            result = singleLine(text: trimmed, start: start, frame: frame, detail: detail, in: element, bounds: bounds)
        }
        guard detail.startAtWord else { return result }
        return result.locatingWord(under: point, fallback: character.map { $0 - start })
    }

    /// Only find the word to start at. The highlight looks for each word as it's spoken.
    private static func passage(text: String, start: Int, line: TextBox, detail: CaptureDetail, in element: AXUIElement?,
                                bounds: @escaping (NSRange) -> CGRect?) -> Passage {
        var words = [TextBox]()
        if detail.startAtWord {
            var attempts = 0
            let deadline = ContinuousClock.now + .milliseconds(300)
            (text as NSString).enumerateSubstrings(in: line.range, options: [.byWords, .substringNotRequired]) { _, word, _, stop in
                guard attempts < 512, .now < deadline, !Task.isCancelled else {
                    stop.pointee = true
                    return
                }
                attempts += 1
                // Pointing at the “$” of “$100” is pointing at the number. In a Hebrew line, a quotation mark can be far from its word.
                let signs = NSRange(Passage.start(ofWordAt: word.location, in: text)..<word.location)
                for part in [word, signs] where part.length > 0 {
                    if let rect = bounds(NSRange(location: start + part.location, length: part.length)) {
                        words.append(TextBox(range: part, rect: rect))
                    }
                }
            }
        }
        var passage = Passage(text: text, words: words, lines: [line])
        if let element { passage.sources = [TextSource(element: element, text: text, location: start, start: 0)] }
        return passage
    }
}

private func axRange(_ raw: CFTypeRef?) -> NSRange? {
    var range = CFRange()
    guard unpack(raw, type: .cfRange, into: &range),
          range.location >= 0, range.length >= 0, range.location <= Int.max - range.length else { return nil }
    return NSRange(location: range.location, length: range.length)
}

private func unpack(_ raw: CFTypeRef?, type: AXValueType, into destination: UnsafeMutableRawPointer) -> Bool {
    guard let raw, CFGetTypeID(raw) == AXValueGetTypeID() else { return false }
    return AXValueGetValue(raw as! AXValue, type, destination)
}

extension AXUIElement {
    var pid: pid_t? {
        var pid: pid_t = 0
        return AXUIElementGetPid(self, &pid) == .success ? pid : nil
    }

    var role: String? { value(kAXRoleAttribute) as? String }
    var isLeaf: Bool { (value(kAXChildrenAttribute) as? [AXUIElement])?.isEmpty != false }

    func value(_ key: String, _ parameter: CFTypeRef? = nil) -> CFTypeRef? {
        try? checkedValue(key, parameter)
    }

    func checkedValue(_ key: String, _ parameter: CFTypeRef? = nil) throws -> CFTypeRef? {
        try CaptureAccessibility.checkTime()
        var result: CFTypeRef?
        let status: AXError
        if let parameter {
            status = AXUIElementCopyParameterizedAttributeValue(self, key as CFString, parameter, &result)
        } else {
            status = AXUIElementCopyAttributeValue(self, key as CFString, &result)
        }
        try CaptureAccessibility.check(status)
        return result
    }

    func markers(_ key: String, _ parameter: CFTypeRef? = nil) -> AXTextMarkerRange? {
        guard let raw = value(key, parameter), CFGetTypeID(raw) == AXTextMarkerRangeGetTypeID() else { return nil }
        return (raw as! AXTextMarkerRange)
    }

    /// The range between two markers in any order
    func sorted(_ one: AXTextMarker, _ other: AXTextMarker) -> AXTextMarkerRange? {
        markers("AXTextMarkerRangeForUnorderedTextMarkers", [one, other] as CFArray)
    }

    func end(of element: AXUIElement) -> AXTextMarker? {
        markers("AXTextMarkerRangeForUIElement", element).map(AXTextMarkerRangeCopyEndMarker)
    }

    func length(from start: AXTextMarker, to end: AXTextMarker) -> Int? {
        value("AXLengthForTextMarkerRange", AXTextMarkerRangeCreate(kCFAllocatorDefault, start, end)) as? Int
    }

    func marker(_ key: String, _ parameter: CFTypeRef) -> AXTextMarker? {
        guard let raw = value(key, parameter), CFGetTypeID(raw) == AXTextMarkerGetTypeID() else { return nil }
        return (raw as! AXTextMarker)
    }

    /// Whether an element answers what it knows, and that isn't part of it.
    func lacks(_ parameterizedAttribute: String) -> Bool {
        var names: CFArray?
        guard AXUIElementCopyParameterizedAttributeNames(self, &names) == .success, let names = names as? [String] else { return false }
        return !names.contains(parameterizedAttribute)
    }

    func element(_ key: String) throws -> AXUIElement? {
        guard let raw = try checkedValue(key), CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        return (raw as! AXUIElement)
    }

    var isProtected: Bool {
        get throws {
            try checkedValue(kAXSubroleAttribute) as? String == kAXSecureTextFieldSubrole
                || checkedValue(CaptureAccessibility.protectedContentAttribute) as? Bool == true
        }
    }

    var frame: CGRect? {
        Self.frame(position: value(kAXPositionAttribute), size: value(kAXSizeAttribute))
    }

    private static func frame(position: CFTypeRef?, size rawSize: CFTypeRef?) -> CGRect? {
        var point = CGPoint.zero
        var size = CGSize.zero
        guard unpack(position, type: .cgPoint, into: &point), unpack(rawSize, type: .cgSize, into: &size)
        else { return nil }
        return CGRect(origin: point, size: size)
    }

    /// Fetch metadata in one round trip per node. Request text separately,
    /// only after the role and both protection checks permit reading it.
    func pageAttributes() throws -> (role: String, subrole: String?, frame: CGRect?)? {
        let keys = [kAXRoleAttribute, kAXSubroleAttribute, CaptureAccessibility.protectedContentAttribute,
                    kAXPositionAttribute, kAXSizeAttribute]
        var raw: CFArray?
        let status = AXUIElementCopyMultipleAttributeValues(self, keys as CFArray, [], &raw)
        if status == .notImplemented || status == .attributeUnsupported {
            guard try !isProtected, let role else { return nil }
            return (role, value(kAXSubroleAttribute) as? String, frame)
        }
        guard status == .success, let values = raw as? [CFTypeRef], values.count == keys.count,
              let role = values[0] as? String else { return nil }
        for field in values[1...2] {
            var error = AXError.success
            if unpack(field, type: .axError, into: &error) { try CaptureAccessibility.check(error) }
        }
        guard values[1] as? String != kAXSecureTextFieldSubrole, values[2] as? Bool != true else { return nil }
        return (role, values[1] as? String, Self.frame(position: values[3], size: values[4]))
    }

    func range(at point: CGPoint) -> NSRange? {
        var position = point
        guard let parameter = AXValueCreate(.cgPoint, &position) else { return nil }
        return axRange(value(kAXRangeForPositionParameterizedAttribute, parameter))
    }

    func line(at index: Int) -> NSRange? {
        guard let number = value(kAXLineForIndexParameterizedAttribute, index as NSNumber) as? NSNumber,
              let line = axRange(value(kAXRangeForLineParameterizedAttribute, number)) else { return nil }
        // For the first letter of a line, a text view with TextKit 1 can answer with the line before it.
        guard index == NSMaxRange(line), number.intValue < .max,
              let next = axRange(value(kAXRangeForLineParameterizedAttribute, number.intValue + 1 as NSNumber)),
              NSLocationInRange(index, next) else { return line }
        return next
    }

    func selectedRange() throws -> NSRange? { axRange(try checkedValue(kAXSelectedTextRangeAttribute)) }

    func string(in range: NSRange) throws -> String? {
        try string(in: range) { try checkedValue(kAXValueAttribute) as? NSString }
    }

    func string(in range: NSRange, of value: () throws -> NSString?) throws -> String? {
        var source = CFRange(location: range.location, length: range.length)
        guard let valueRange = AXValueCreate(.cfRange, &source) else { return nil }
        if let text = try checkedValue(kAXStringForRangeParameterizedAttribute, valueRange) as? String { return text }
        guard let text = try value(), NSMaxRange(range) <= text.length else { return nil }
        return text.substring(with: range)
    }

    func text(from start: Int) -> String? {
        if let end = (value(kAXNumberOfCharactersAttribute) as? NSNumber)?.intValue, end > start,
           let text = try? string(in: NSRange(location: start, length: end - start)),
           text.utf16.count == end - start { return text }
        guard let text = value(kAXValueAttribute) as? NSString, start < text.length else { return nil }
        return text.substring(from: start)
    }

    func bounds(for range: NSRange) -> CGRect? {
        try? checkedBounds(for: range)
    }

    func checkedBounds(for range: NSRange) throws -> CGRect? {
        var source = CFRange(location: range.location, length: range.length)
        var rect = CGRect.zero
        guard let valueRange = AXValueCreate(.cfRange, &source),
              unpack(try checkedValue(kAXBoundsForRangeParameterizedAttribute, valueRange), type: .cgRect, into: &rect),
              !rect.isEmpty, !rect.isInfinite, rect.minX.isFinite, rect.minY.isFinite,
              rect.maxX.isFinite, rect.maxY.isFinite else { return nil }
        return rect
    }
}
