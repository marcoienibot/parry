import ApplicationServices
import CoreML
import Foundation
import ScreenCaptureKit
import Vision

/// Hover retains the line frame in every mode so dwell suppression can use it.
public enum CaptureDetail: Sendable { case words, lines, none }

package enum CaptureResult: Equatable, Sendable {
    case found(Passage)
    /// Selection or protection checks prevent further capture, including OCR.
    case blocked
    case pointAccessDenied
    /// A transient app role failure permits a fresh Accessibility read, never OCR.
    case retryOnly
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

    package func readResult(at point: CGPoint, allowOCR: Bool, detail: CaptureDetail) async -> CaptureResult {
        guard point.x.isFinite, point.y.isFinite, !Task.isCancelled else { return .blocked }
        return await worker.read(allowOCR: allowOCR) {
            CaptureAccessibility.read(at: point, detail: detail, trusted: AXIsProcessTrusted())
        } ocr: {
            await CaptureOCR.readScreen(at: point, detail: detail)
        }
    }
}

actor CaptureWorker {
    func read(allowOCR: Bool, accessibility: () -> CaptureResult, ocr: () async -> Passage?) async -> CaptureResult {
        // Chrome can return a container while it locates the text. Limit
        // retries because the browser may never expose line positions.
        // Each attempt rechecks trust, selection and protection.
        var result = CaptureResult.blocked
        for attempt in 0...2 {
            if attempt > 0 {
                do { try await Task.sleep(for: .milliseconds(80)) } catch { return .blocked }
            }
            guard !Task.isCancelled else { return .blocked }
            result = accessibility()
            guard !Task.isCancelled else { return .blocked }
            guard result == .unavailable || result == .retryOnly else { return result }
        }
        guard result == .unavailable else { return .blocked }
        guard allowOCR, let passage = await ocr() else { return .unavailable }
        return .found(passage)
    }
}

enum CaptureOCR {
    static func readScreen(at point: CGPoint, detail: CaptureDetail) async -> Passage? {
        var display = CGDirectDisplayID()
        var count: UInt32 = 0
        guard !Task.isCancelled, CGPreflightScreenCaptureAccess(),
              CGGetDisplaysWithPoint(point, 1, &display, &count) == .success, count == 1 else { return nil }
        let crop = crop(around: point, on: CGDisplayBounds(display))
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
        guard detail == .words else { return Passage(text: text, lines: lines) }
        var words = [TextBox]()
        text.enumerateSubstrings(in: text.startIndex..., options: [.byWords, .substringNotRequired]) { _, range, _, _ in
            if let observation = try? candidate.boundingBox(for: range) {
                words.append(TextBox(range: NSRange(range, in: text), rect: screenRect(observation.boundingBox, in: crop)))
            }
        }
        return Passage(text: text, words: words, lines: lines)
    }
}
