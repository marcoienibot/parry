import ApplicationServices
import Foundation

enum CaptureAccessibility {
    enum Result {
        case found(Passage)
        /// A known selection or protected field must never fall through to OCR.
        case blocked
        case unavailable
    }

    static func read(at point: CGPoint) -> Result {
        let system = AXUIElementCreateSystemWide()
        // An unresponsive app should not stall subsequent shortcuts for six seconds.
        AXUIElementSetMessagingTimeout(system, 0.2)
        let focused = system.element(kAXFocusedUIElementAttribute)
            ?? system.element(kAXFocusedApplicationAttribute)?.element(kAXFocusedUIElementAttribute)
        let focusPath = ancestry(of: focused)
        guard !focusPath.contains(where: \.isProtected) else { return .blocked }
        for element in focusPath {
            guard !Task.isCancelled else { return .blocked }
            if let result = selection(in: element) { return result }
        }

        var hit: AXUIElement?
        AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit)
        let hitPath = ancestry(of: hit)
        guard !hitPath.contains(where: \.isProtected) else { return .blocked }
        for element in hitPath {
            guard !Task.isCancelled else { return .blocked }
            if let result = hoveredLine(in: element, at: point) { return .found(result) }
        }
        // Some labels expose their value and frame but no text range API.
        if let element = hitPath.first, let passage = label(in: element, at: point) {
            return .found(passage)
        }
        return .unavailable
    }

    private static func ancestry(of element: AXUIElement?) -> [AXUIElement] {
        var path = [AXUIElement]()
        var next = element
        while let current = next, path.count < 6, !Task.isCancelled {
            path.append(current)
            next = current.element(kAXParentAttribute)
        }
        return path
    }

    private static func selection(in element: AXUIElement) -> Result? {
        let range = axRange(element.value(kAXSelectedTextRangeAttribute))
        var selected = element.value(kAXSelectedTextAttribute) as? String
        if let range, range.length > 0, selected?.isEmpty != false {
            selected = element.string(in: range)
        }
        guard let text = selected, !text.isEmpty else {
            return (range?.length ?? 0) > 0 ? .blocked : nil
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .blocked }
        let visible = axRange(element.value(kAXVisibleCharacterRangeAttribute))
        let passage = CaptureLayout.selection(text: text, range: range, visible: visible,
                                              lineAt: element.line, bounds: element.bounds)
        return .found(passage)
    }

    private static func hoveredLine(in element: AXUIElement, at point: CGPoint) -> Passage? {
        var position = point
        guard let parameter = AXValueCreate(.cgPoint, &position),
              let character = axRange(element.value(kAXRangeForPositionParameterizedAttribute, parameter)),
              var range = element.line(at: character.location), range.length > 0,
              let raw = element.string(in: range), raw.utf16.count <= range.length else { return nil }
        // Bounds that include a newline can stretch to the edge of the editor.
        let visible = (raw as NSString).rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines.inverted)
        guard visible.location != NSNotFound else { return nil }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        range = NSRange(location: range.location + visible.location, length: text.utf16.count)
        guard let frame = element.bounds(for: range),
              frame.insetBy(dx: -3, dy: -3).contains(point) else { return nil }
        return CaptureLayout.singleLine(text: text, start: range.location, frame: frame, bounds: element.bounds)
    }

    private static func label(in element: AXUIElement, at point: CGPoint) -> Passage? {
        guard let role = element.value(kAXRoleAttribute) as? String,
              [kAXStaticTextRole, kAXTextFieldRole, kAXButtonRole, "AXLink"].contains(role),
              let frame = element.frame, frame.contains(point), frame.height <= 48,
              let text = (element.value(kAXValueAttribute) as? String) ?? (element.value(kAXTitleAttribute) as? String),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              text.rangeOfCharacter(from: .newlines) == nil else { return nil }
        return CaptureLayout.singleLine(text: text, start: 0, frame: frame, bounds: element.bounds)
    }
}

/// Keep all document offsets local to this boundary. AX ranges refer to the
/// whole editor; the speech and highlighting engines use passage-relative ranges.
enum CaptureLayout {
    static func singleLine(text: String, start: Int, frame: CGRect, bounds: @escaping (NSRange) -> CGRect?) -> Passage {
        let range = NSRange(location: 0, length: text.utf16.count)
        let words = words(in: text, range: range, start: start, bounds: bounds)
        return Passage(text: text, words: words, lines: [TextBox(range: range, rect: frame)])
    }

    static func selection(text: String, range: NSRange?, visible: NSRange?,
                          lineAt: (Int) -> NSRange?, bounds: @escaping (NSRange) -> CGRect?) -> Passage {
        // A browser may expose the selection without document offsets, or
        // normalize its line endings. Never infer offsets into adjacent text.
        guard let range, range.length == text.utf16.count else {
            return Passage(text: text, isSelection: true)
        }
        let slice = visible.map { NSIntersectionRange($0, range) } ?? range
        guard slice.length > 0 else { return Passage(text: text, isSelection: true) }
        var lines = [TextBox]()
        var index = slice.location
        let nsText = text as NSString
        let deadline = ContinuousClock.now + .milliseconds(300)

        // Intersect each wrapped line with the selection, including partial
        // words at either end. Older clients may only support hard line breaks.
        while index < NSMaxRange(slice), lines.count < 128, !Task.isCancelled, .now < deadline {
            let local = index - range.location
            var contentsEnd = 0
            var hardEnd = 0
            nsText.getLineStart(nil, end: &hardEnd, contentsEnd: &contentsEnd,
                                for: NSRange(location: local, length: 0))
            var end = min(range.location + contentsEnd, NSMaxRange(slice))
            var next = range.location + hardEnd
            if let visual = lineAt(index), NSLocationInRange(index, visual), NSMaxRange(visual) < end {
                end = NSMaxRange(visual)
                next = end
            }
            if end > index, let rect = bounds(NSRange(location: index, length: end - index)) {
                lines.append(TextBox(range: NSRange(location: local, length: end - index), rect: rect))
            }
            guard next > index else { break }
            index = next
        }
        let local = NSRange(location: slice.location - range.location, length: slice.length)
        let words = words(in: text, range: local, start: range.location, deadline: deadline, bounds: bounds)
        return Passage(text: text, words: words, lines: lines, isSelection: true)
    }

    private static func words(in text: String, range: NSRange, start: Int,
                              deadline: ContinuousClock.Instant = .now + .milliseconds(300),
                              bounds: @escaping (NSRange) -> CGRect?) -> [TextBox] {
        // Bound IPC even when an app omits AXVisibleCharacterRange on Select All.
        var boxes = [TextBox]()
        var attempts = 0
        (text as NSString).enumerateSubstrings(in: range, options: [.byWords, .substringNotRequired]) { _, word, _, stop in
            guard attempts < 512, .now < deadline, !Task.isCancelled else {
                stop.pointee = true
                return
            }
            attempts += 1
            if let rect = bounds(NSRange(location: start + word.location, length: word.length)) {
                boxes.append(TextBox(range: word, rect: rect))
            }
        }
        return boxes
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

private extension AXUIElement {
    func value(_ key: String, _ parameter: CFTypeRef? = nil) -> CFTypeRef? {
        var result: CFTypeRef?
        if let parameter {
            AXUIElementCopyParameterizedAttributeValue(self, key as CFString, parameter, &result)
        } else {
            AXUIElementCopyAttributeValue(self, key as CFString, &result)
        }
        return result
    }

    func element(_ key: String) -> AXUIElement? {
        guard let raw = value(key), CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        return (raw as! AXUIElement)
    }

    var isProtected: Bool {
        value(kAXSubroleAttribute) as? String == kAXSecureTextFieldSubrole
            || value("AXProtectedContent") as? Bool == true
    }

    var frame: CGRect? {
        var point = CGPoint.zero
        var size = CGSize.zero
        guard unpack(value(kAXPositionAttribute), type: .cgPoint, into: &point),
              unpack(value(kAXSizeAttribute), type: .cgSize, into: &size) else { return nil }
        return CGRect(origin: point, size: size)
    }

    func line(at index: Int) -> NSRange? {
        guard let number = value(kAXLineForIndexParameterizedAttribute, index as NSNumber) as? NSNumber else { return nil }
        return axRange(value(kAXRangeForLineParameterizedAttribute, number))
    }

    func string(in range: NSRange) -> String? {
        var source = CFRange(location: range.location, length: range.length)
        guard let valueRange = AXValueCreate(.cfRange, &source) else { return nil }
        if let text = value(kAXStringForRangeParameterizedAttribute, valueRange) as? String { return text }
        guard let text = value(kAXValueAttribute) as? NSString, NSMaxRange(range) <= text.length else { return nil }
        return text.substring(with: range)
    }

    func bounds(for range: NSRange) -> CGRect? {
        var source = CFRange(location: range.location, length: range.length)
        var rect = CGRect.zero
        guard let valueRange = AXValueCreate(.cfRange, &source),
              unpack(value(kAXBoundsForRangeParameterizedAttribute, valueRange), type: .cgRect, into: &rect),
              !rect.isEmpty, !rect.isInfinite, rect.minX.isFinite, rect.minY.isFinite,
              rect.maxX.isFinite, rect.maxY.isFinite else { return nil }
        return rect
    }
}
