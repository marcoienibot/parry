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
    package var isHover = false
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

    /// The process that owns the window at a point and the window's frame, without asking any app.
    /// Accessibility doesn't name the app that denies a hit.
    @MainActor package static func windowOwner(at point: CGPoint) -> (pid: pid_t, frame: CGRect)? {
        guard let height = NSScreen.screens.first?.frame.height else { return nil }
        let location = NSPoint(x: point.x, y: height - point.y)
        let number = NSWindow.windowNumber(at: location, belowWindowWithWindowNumber: 0)
        guard let id = CGWindowID(exactly: number), id != kCGNullWindowID,
              let window = (CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]])?.first,
              let pid = window[kCGWindowOwnerPID as String] as? pid_t,
              let bounds = window[kCGWindowBounds as String] as? NSDictionary,
              let frame = CGRect(dictionaryRepresentation: bounds) else { return nil }
        return (pid, frame)
    }

    /// Without a point, only a selection can be read.
    package func readResult(at point: CGPoint?, allowOCR: Bool, detail: CaptureDetail,
                            ignoringSelection: Int? = nil) async -> CaptureResult {
        if let point, !point.x.isFinite || !point.y.isFinite { return .blocked }
        guard !Task.isCancelled else { return .blocked }
        let result = await worker.read(at: point, allowOCR: allowOCR, detail: detail, ignoringSelection: ignoringSelection)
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

    func read(at point: CGPoint?, allowOCR: Bool, detail: CaptureDetail, ignoringSelection: Int?) async -> CaptureResult {
        guard !Task.isCancelled else { return .blocked }
        let result = await accessibility(read: { previous in
            CaptureAccessibility.read(at: point, detail: detail, trusted: AXIsProcessTrusted(), previous: previous,
                                      ignoringSelection: ignoringSelection)
        }, browser: {
            guard let point else { return nil }
            return await TextCapture.windowOwner(at: point).flatMap {
                let app = NSRunningApplication(processIdentifier: $0.pid)
                return ChromeCapture.mayRead(app?.bundleIdentifier, at: app?.bundleURL) ? $0.pid : nil
            }
        })
        guard !Task.isCancelled else { return .blocked }
        guard case .unavailable = result, let point, allowOCR, CGPreflightScreenCaptureAccess() else { return result }
        var display = CGDirectDisplayID()
        var count: UInt32 = 0
        guard CGGetDisplaysWithPoint(point, 1, &display, &count) == .success, count == 1 else { return .unavailable }
        let crop = CaptureOCR.crop(around: point, on: CGDisplayBounds(display))
        guard let passage = await CaptureOCR.readScreen(in: crop, at: point, detail: detail) else { return .unavailable }
        return .found(passage)
    }
}

enum CaptureOCR {
    static func readScreen(in crop: CGRect, at point: CGPoint, detail: CaptureDetail) async -> Passage? {
        let config = SCScreenshotConfiguration()
        config.showsCursor = false
        config.dynamicRange = .sdr
        guard let output = try? await SCScreenshotManager.captureScreenshot(rect: crop, configuration: config),
              let image = output.sdrImage, !Task.isCancelled else { return nil }
        let passage = autoreleasepool { read(image: image, in: crop, at: point, detail: detail) }
        return Task.isCancelled ? nil : passage
    }

    /// Keep a full line in view even with the pointer at either end. Crop vertically
    /// so that Vision sees only a few lines at the display's native resolution.
    static func crop(around point: CGPoint, on display: CGRect) -> CGRect {
        let width = min(display.width, 1800)
        let height = min(display.height, 112)
        return CGRect(
            x: max(display.minX, min(floor(point.x - width / 2), display.maxX - width)),
            y: max(display.minY, min(floor(point.y - height / 2), display.maxY - height)),
            width: width,
            height: height
        )
    }

    /// Vision's origin is the lower left. Use the actual crop in points, not
    /// the CGImage's pixel dimensions or the primary screen's backing scale.
    static func screenRect(_ box: CGRect, in crop: CGRect) -> CGRect {
        CGRect(x: crop.minX + box.minX * crop.width, y: crop.minY + (1 - box.maxY) * crop.height,
               width: box.width * crop.width, height: box.height * crop.height)
    }

    static func read(image: CGImage, in crop: CGRect, at point: CGPoint, detail: CaptureDetail = .words) -> Passage? {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.automaticallyDetectsLanguage = true
        request.minimumTextHeight = 0.035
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
        let hits = (request.results ?? []).compactMap { observation -> (VNRecognizedText, CGRect)? in
            let rect = screenRect(observation.boundingBox, in: crop)
            guard rect.insetBy(dx: -3, dy: -3).contains(point),
                  let candidate = observation.topCandidates(1).first,
                  !candidate.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return (candidate, rect)
        }
        guard let (candidate, line) = hits.min(by: { abs($0.1.midY - point.y) < abs($1.1.midY - point.y) }),
              !Task.isCancelled else { return nil }
        let text = candidate.string
        let full = NSRange(location: 0, length: text.utf16.count)
        let lines = [TextBox(range: full, rect: line)]
        guard detail.measureWords || detail.startAtWord else { return Passage(text: text, lines: lines) }
        var words = [TextBox]()
        text.enumerateSubstrings(in: text.startIndex..., options: [.byWords, .substringNotRequired]) { _, range, _, _ in
            if let observation = try? candidate.boundingBox(for: range) {
                words.append(TextBox(range: NSRange(range, in: text), rect: screenRect(observation.boundingBox, in: crop)))
            }
        }
        let passage = Passage(text: text, words: words, lines: lines)
        return detail.startAtWord ? passage.locatingWord(under: point) : passage
    }
}
