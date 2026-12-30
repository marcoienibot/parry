import AppKit
import CoreML
import Foundation
import ScreenCaptureKit
import Vision

/// The reading start and the highlight are independent. Even without word
/// highlights, a reading may need word positions on the pointed row.
public struct CaptureDetail: Sendable, Equatable {
    public static let words = CaptureDetail(measureWords: true)
    public static let lines = CaptureDetail(measureWords: false)

    /// Only text from an image needs its words measured before reading.
    let measureWords: Bool
    package var startAtWord = false
}

package enum CaptureResult: Sendable {
    case found(Passage)
    /// Selection or protection checks prevent further capture, including OCR.
    case blocked
    case pointAccessDenied
    /// Only this result permits an OCR fallback.
    case unavailable
}

/// One request per dwell or shortcut. Blocking Accessibility and Vision work runs
/// on a separate actor, never on the main actor or for every mouse movement.
public final class TextCapture: Sendable {
    private let worker = CaptureWorker()

    public init() {}

    /// The point uses Quartz screen coordinates, including on secondary displays.
    public func read(at point: CGPoint, allowOCR: Bool, detail: CaptureDetail = .words) async -> Passage? {
        if case .found(let passage) = await readResult(at: point, allowOCR: allowOCR, detail: detail) {
            return passage
        }
        return nil
    }

    package static func checkAccess(to bundleID: String?, prompt: Bool = false) -> Bool {
        var options: [String: Any] = [:]
        if #available(macOS 27.3, *), let bundleID {
            options[kAXTrustedCheckOptionTargetBundleIdentifier as String] = bundleID
        }
        if prompt { options[kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String] = true }
        return AXIsProcessTrustedWithOptions(options as CFDictionary)
    }

    /// The window at a point. Overlays that let clicks through don't count, like the highlight.
    @MainActor package static func window(at point: CGPoint) -> CGWindowID? {
        guard let height = NSScreen.screens.first?.frame.height else { return nil }
        let number = NSWindow.windowNumber(at: NSPoint(x: point.x, y: height - point.y), belowWindowWithWindowNumber: 0)
        return CGWindowID(exactly: number).flatMap { $0 == kCGNullWindowID ? nil : $0 }
    }

    /// The apps to go on asking if another one comes to the front after the shortcut.
    package struct Target: Sendable {
        let front: pid_t
        let pointed: pid_t?

        package init(front: pid_t, pointed: pid_t?) { (self.front, self.pointed) = (front, pointed) }
    }

    /// The process that owns the window at a point and the window's frame, without asking any app.
    /// Accessibility doesn't name the app that denies a hit.
    @MainActor package static func windowOwner(at point: CGPoint) -> (pid: pid_t, frame: CGRect)? {
        guard let id = window(at: point),
              let window = (CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]])?.first,
              let pid = window[kCGWindowOwnerPID as String] as? pid_t,
              let bounds = window[kCGWindowBounds as String] as? NSDictionary,
              let frame = CGRect(dictionaryRepresentation: bounds) else { return nil }
        return (pid, frame)
    }

    /// Without a point, only a selection can be read.
    package func readResult(at point: CGPoint?, allowOCR: Bool, detail: CaptureDetail,
                            ignoringSelection: Int? = nil, target: Target? = nil) async -> CaptureResult {
        if let point, !point.x.isFinite || !point.y.isFinite { return .blocked }
        guard !Task.isCancelled else { return .blocked }
        let result = await worker.read(at: point, allowOCR: allowOCR, detail: detail,
                                       ignoringSelection: ignoringSelection, target: target)
        guard detail.startAtWord, case .found(let passage) = result else { return result }
        return .found(passage.startingAtPointedWord())
    }

    package func requestPositions(of passage: Passage) async {
        await ChromeCapture.requestPositions(of: passage) { await worker.requestPositions($0) }
    }
}

actor CaptureWorker {
    var positionRequests = [pid_t: ContinuousClock.Instant]()
    var unanswered: (chrome: ChromeCapture, time: ContinuousClock.Instant)?

    func read(at point: CGPoint?, allowOCR: Bool, detail: CaptureDetail,
              ignoringSelection: Int?, target: TextCapture.Target?) async -> CaptureResult {
        guard !Task.isCancelled else { return .blocked }
        let result = await accessibility(read: { previous in
            CaptureAccessibility.read(at: point, detail: detail, trusted: AXIsProcessTrusted(), previous: previous,
                                      ignoringSelection: ignoringSelection, target: target)
        }, browser: {
            guard let point else { return nil }
            let owner = if let target { target.pointed } else { await TextCapture.windowOwner(at: point)?.pid }
            return owner.flatMap {
                let app = NSRunningApplication(processIdentifier: $0)
                return ChromeCapture.mayRead(app?.bundleIdentifier, at: app?.bundleURL) ? $0 : nil
            }
        })
        guard !Task.isCancelled else { return .blocked }
        guard case .unavailable = result, let point, allowOCR, CGPreflightScreenCaptureAccess(),
              let id = await TextCapture.window(at: point),
              let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
              let window = content.windows.first(where: { $0.windowID == id }) else { return result }
        // The window can belong to another app now.
        if let target, NSWorkspace.shared.frontmostApplication?.processIdentifier != target.front { return .blocked }
        guard var passage = await CaptureOCR.read(window, at: point, detail: detail, isControl: CaptureAccessibility.isControl(at: point))
        else { return result }
        passage.window = id
        // The part of the screen with a menu can show another window too.
        if CaptureOCR.isMenu(layer: window.windowLayer), await !passage.isUncovered(at: passage.lines[0].rect) { return result }
        return .found(passage)
    }
}

enum CaptureOCR {
    private static let strip: CGFloat = 112

    /// The picture only has this window, also where another one covers it. A menu shows on the screen only.
    static func read(_ window: SCWindow, at point: CGPoint, detail: CaptureDetail, isControl: Bool) async -> Passage? {
        let isMenu = isMenu(layer: window.windowLayer), isControl = isControl || isMenu
        var display = CGDirectDisplayID(), count: UInt32 = 0
        guard CGGetDisplaysWithPoint(point, 1, &display, &count) == .success, count == 1 else { return nil }
        let crop = crop(around: point, in: window.frame, on: CGDisplayBounds(display), height: isControl ? strip : 400)
        guard crop.contains(point) else { return nil } // The window just moved away.
        let config = SCScreenshotConfiguration()
        config.showsCursor = false
        config.dynamicRange = .sdr
        let output: SCScreenshotOutput?
        if isMenu {
            output = try? await SCScreenshotManager.captureScreenshot(rect: crop, configuration: config)
        } else {
            config.sourceRect = crop.offsetBy(dx: -window.frame.minX, dy: -window.frame.minY)
            config.ignoreShadows = true // They would move the text.
            config.includeChildWindows = false
            let filter = SCContentFilter(desktopIndependentWindow: window)
            output = try? await SCScreenshotManager.captureScreenshot(contentFilter: filter, configuration: config)
        }
        guard let image = output?.sdrImage, !Task.isCancelled else { return nil }
        let passage = autoreleasepool { read(image: image, in: crop, at: point, detail: detail, isControl: isControl) }
        return Task.isCancelled ? nil : passage
    }

    /// The picture of an open menu is empty, and that of the menu bar has only letters without a background.
    static func isMenu(layer: Int) -> Bool {
        [CGWindowLevelKey.popUpMenuWindow, .mainMenuWindow].contains { layer == Int(CGWindowLevelForKey($0)) }
    }

    /// Keep a full line in view even with the pointer at either end, and the text below it. Each row that
    /// Vision recognizes delays the voice, so leave out the rest of a long page, and what's beyond the display.
    static func crop(around point: CGPoint, in window: CGRect, on display: CGRect, height: CGFloat = 400) -> CGRect {
        let window = window.intersection(display)
        let width = min(window.width, 1800), top = max(window.minY, floor(point.y - strip / 2))
        return CGRect(x: max(window.minX, min(floor(point.x - width / 2), window.maxX - width)), y: top,
                      width: width, height: min(window.maxY - top, height))
    }

    /// Vision's origin is the lower left. Use the actual crop in points, not
    /// the CGImage's pixel dimensions or the primary screen's backing scale.
    static func screenRect(_ box: CGRect, in crop: CGRect) -> CGRect {
        CGRect(x: crop.minX + box.minX * crop.width, y: crop.minY + (1 - box.maxY) * crop.height,
               width: box.width * crop.width, height: box.height * crop.height)
    }

    /// The rows of the pointed text from the pointed one on, as places in `boxes`. Stop at a large gap, at a row that the
    /// crop cuts off, and where two columns or cells follow.
    static func block(from first: Int, in boxes: [CGRect], crop: CGRect) -> [Int] {
        var rows = [first], column = boxes[first]
        // An indented row can start after the end of a short one.
        func isInColumn(_ box: CGRect) -> Bool {
            min(box.maxX, column.maxX) - max(box.minX, column.minX) > min(box.width, column.width) / 2
                || min(abs(box.minX - column.minX), abs(box.maxX - column.maxX)) < box.height * 3
        }
        for i in boxes.indices.sorted(by: { boxes[$0].minY < boxes[$1].minY }) {
            let box = boxes[i], last = boxes[rows.last!]
            guard box.midY > last.maxY, isInColumn(box) else { continue }
            guard box.minY - last.maxY < max(box.height, last.height) * 2, box.maxY < crop.maxY - 2,
                  !boxes.indices.contains(where: { $0 != i && isInColumn(boxes[$0]) && TextBox.gapOnSameLine(boxes[$0], box) != nil })
            else { break }
            rows.append(i)
            column = column.union(box)
        }
        return rows
    }

    static func read(image: CGImage, in crop: CGRect, at point: CGPoint, detail: CaptureDetail = .words,
                     isControl: Bool = false) -> Passage? {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.automaticallyDetectsLanguage = true
        request.minimumTextHeight = Float(4 / crop.height)
        // Avoid waiting on a cold Neural Engine compiler for this small crop.
        // Leave the system default on devices without GPU support for this stage.
        if let devices = try? request.supportedComputeStageDevices[.main] {
            for case let .gpu(gpu) in devices {
                request.setComputeDevice(.gpu(gpu), for: .main)
                break
            }
        }
        do {
            try VNImageRequestHandler(cgImage: image).perform([request])
        } catch {
            return nil
        }
        let found = (request.results ?? []).compactMap { observation -> (text: VNRecognizedText, rect: CGRect)? in
            guard let candidate = observation.topCandidates(1).first,
                  !candidate.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return (candidate, screenRect(observation.boundingBox, in: crop))
        }
        guard !Task.isCancelled else { return nil }
        guard let first = found.indices.filter({ found[$0].rect.insetBy(dx: -3, dy: -3).contains(point) })
                .min(by: { abs(found[$0].rect.midY - point.y) < abs(found[$1].rect.midY - point.y) }) else {
            // Vision can miss all of the small text in a large picture.
            guard crop.height > strip, let top = image.cropping(to: CGRect(
                x: 0, y: 0, width: image.width, height: Int(CGFloat(image.height) * strip / crop.height))) else { return nil }
            return read(image: top, in: CGRect(x: crop.minX, y: crop.minY, width: crop.width, height: strip), at: point,
                        detail: detail, isControl: isControl)
        }
        let rows = (isControl ? [first] : block(from: first, in: found.map(\.rect), crop: crop)).map { found[$0] }
        let gaps = zip(rows, rows.dropFirst()).map { $1.rect.minY - $0.rect.maxY }, smallest = gaps.min() ?? 0
        var text = "", words = [TextBox](), lines = [TextBox]()
        for (i, (row, rect)) in rows.enumerated() {
            if i > 0 {
                // A paragraph has more space around it than its rows have between them.
                let height = min(rect.height, rows[i - 1].rect.height), gap = gaps[i - 1]
                text += gap > min(smallest + height / 2, height * 1.5) ? "\n\n" : "\n"
            }
            let start = text.utf16.count
            text += row.string
            lines.append(TextBox(range: NSRange(location: start, length: row.string.utf16.count), rect: rect))
            guard detail.measureWords || detail.startAtWord && i == 0 else { continue }
            row.string.enumerateSubstrings(in: row.string.startIndex..., options: [.byWords, .substringNotRequired]) { _, range, _, _ in
                if let observation = try? row.boundingBox(for: range) {
                    let word = NSRange(range, in: row.string)
                    words.append(TextBox(range: NSRange(location: start + word.location, length: word.length),
                                         rect: screenRect(observation.boundingBox, in: crop)))
                }
            }
        }
        let passage = Passage(text: text, words: words, lines: lines)
        return detail.startAtWord ? passage.locatingWord(under: point) : passage
    }
}
