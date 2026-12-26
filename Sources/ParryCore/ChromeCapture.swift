import AppKit
import ApplicationServices

/// Chrome can expose just the scroll area, then the text without its glyph
/// positions. Each stage needs a different request to the browser process.
struct ChromeCapture: Equatable {
    enum Need: Equatable {
        case focus
        case document
        case positions(String)
    }

    let pid: pid_t
    let need: Need

    static func supports(_ bundle: String?) -> Bool {
        switch bundle {
        case "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.dev",
             "com.google.Chrome.canary", "org.chromium.Chromium": true
        default: false
        }
    }

    static func browserPID(of element: AXUIElement) -> pid_t? {
        guard let pid = element.pid, supports(NSRunningApplication(processIdentifier: pid)?.bundleIdentifier)
        else { return nil }
        return pid
    }

    static func missing(in path: [AXUIElement], at point: CGPoint) throws -> ChromeCapture? {
        guard let hit = path.first, let role = hit.role,
              role == kAXScrollAreaRole || role == kAXStaticTextRole,
              let pid = browserPID(of: hit) else { return nil }
        if role == kAXScrollAreaRole { return ChromeCapture(pid: pid, need: .document) }

        guard path.contains(where: { $0.role == "AXWebArea" }),
              hit.frame?.contains(point) == true,
              let text = try hit.checkedValue(kAXValueAttribute) as? String,
              let first = text.rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines.inverted),
              try hit.checkedBounds(for: NSRange(first, in: text)) == nil else { return nil }
        return ChromeCapture(pid: pid, need: .positions(text))
    }

    func matches(_ hit: AXUIElement?) throws -> Bool {
        guard let hit, hit.pid == pid else { return false }
        guard case let .positions(text) = need else { return true }
        guard hit.role == kAXStaticTextRole else { return false }
        return try hit.checkedValue(kAXValueAttribute) as? String == text
    }

    func request() -> AXError {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.2)
        switch need {
        case .focus, .document:
            var role: CFTypeRef?
            return AXUIElementCopyAttributeValue(app, kAXRoleAttribute as CFString, &role)
        case .positions:
            return AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        }
    }
}

extension CaptureWorker {
    /// Each attempt starts from scratch, including trust, selection and protection.
    /// No AX element survives a suspension.
    func accessibility(read: (ChromeCapture?) -> CaptureAccessibility.Attempt,
                       request: (ChromeCapture) -> AXError = { $0.request() },
                       now: () -> ContinuousClock.Instant = { .now },
                       wait: (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) async -> CaptureResult {
        var previous: ChromeCapture?
        var documentDelays: [Duration] = [.milliseconds(80), .milliseconds(150), .milliseconds(300)]
        var checkpoints: [Duration] = [.milliseconds(150), .milliseconds(2100), .milliseconds(2350), .milliseconds(2800)]
        while !Task.isCancelled {
            let attempt = read(previous)
            guard !Task.isCancelled else { return .blocked }
            let chrome: ChromeCapture
            switch attempt {
            case .complete(let result): return result
            case .pending(let target): chrome = target
            }

            let delay: Duration
            switch chrome.need {
            case .focus, .document:
                guard !documentDelays.isEmpty else { return chrome.need == .focus ? .blocked : .unavailable }
                if previous?.pid != chrome.pid {
                    let status = request(chrome)
                    if status == .apiDisabled { return .pointAccessDenied }
                    guard status == .success else { return .blocked }
                }
                delay = documentDelays.removeFirst()
            case .positions:
                // Chrome enables inline text boxes two seconds after the last request.
                // Keep the start time across cancelled hovers. Let a later read recover
                // if another accessibility client has since disabled the mode.
                let time = now()
                positionRequests = positionRequests.filter { time - $0.value < .seconds(10) }
                let started = positionRequests[chrome.pid] ?? time
                if positionRequests[chrome.pid] == nil {
                    let status = request(chrome)
                    if status == .apiDisabled { return .pointAccessDenied }
                    // Chrome 159 returns notImplemented after accepting this request.
                    // Only a fresh hit with real bounds establishes readiness.
                    guard status == .success || status == .notImplemented || status == .attributeUnsupported
                    else { return .blocked }
                    positionRequests[chrome.pid] = started
                }
                let elapsed = time - started
                checkpoints.removeAll { $0 <= elapsed }
                guard !checkpoints.isEmpty else { return .unavailable }
                delay = checkpoints.removeFirst() - elapsed
            }
            previous = chrome
            do { try await wait(delay) } catch { return .blocked }
        }
        return .blocked
    }
}
