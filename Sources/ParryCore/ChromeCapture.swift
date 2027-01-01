import AppKit
import ApplicationServices

/// Chrome can expose just the scroll area, then the text without its glyph
/// positions. Each stage needs a different request to the browser process.
/// Brave, Edge, Vivaldi and apps made with Electron should do the same, but only Chrome has been tried.
package struct ChromeCapture: Equatable {
    enum Need: Equatable {
        case focus
        case answer
        case document
        case element
        case positions
    }

    let pid: pid_t
    let need: Need
    /// The app and the page under the pointer, once known. Others can take their place during a wait.
    var pointed: pid_t?
    var page: URL?
    /// Another app under the pointer can deny access while Chrome's selection is still unknown.
    var refused = false

    /// Whether the pointer only rests on something. Nobody asked for a reading then.
    @TaskLocal package static var isHover = false

    static func supports(_ bundle: String?) -> Bool {
        switch bundle {
        case "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.dev",
             "com.google.Chrome.canary", "org.chromium.Chromium": true
        default: false
        }
    }

    /// The attribute that makes an app share where its text is, if it's like Chrome. Most of them keep the class of Chromium or Electron.
    static func positionsAttribute(of bundle: String?, at url: URL?,
                                   folders: [String] = ["/Applications/", NSHomeDirectory() + "/Applications/"]) -> String? {
        if supports(bundle) { return "AXEnhancedUserInterface" }
        // In Downloads or on another disk, a look into the app can make macOS ask for permission.
        guard let url, folders.contains(where: url.path.hasPrefix), let app = Bundle(url: url) else { return nil }
        switch app.infoDictionary?["NSPrincipalClass"] as? String {
        case "BrowserCrApplication": return "AXEnhancedUserInterface"
        // Electron has its own, because AppKit reacts to the other one too. The app then hears of a screen reader until it quits,
        // so hovering leaves it alone. VS Code and the editors made from it share this file, and work differently after that.
        case "AtomApplication" where !isHover && app.url(forResource: "product", withExtension: "json", subdirectory: "app") == nil:
            return "AXManualAccessibility"
        default: return nil
        }
    }

    private static func positionsAttribute(of pid: pid_t) -> String? {
        let app = NSRunningApplication(processIdentifier: pid)
        return positionsAttribute(of: app?.bundleIdentifier, at: app?.bundleURL)
    }

    static func isBrowser(_ pid: pid_t) -> Bool { positionsAttribute(of: pid) != nil }

    /// Without access to the browser, a refusal doesn't pass.
    static func mayRead(_ bundle: String?, at url: URL?, checkAccess: (String?) -> Bool = { TextCapture.checkAccess(to: $0) }) -> Bool {
        positionsAttribute(of: bundle, at: url) != nil && checkAccess(bundle)
    }

    /// The address of the outermost document. Chrome can replace its elements during a wait.
    static func page(in path: [AXUIElement]) throws -> URL? {
        try path.last { try $0.checkedValue(kAXRoleAttribute) as? String == "AXWebArea" }?
            .checkedValue(kAXURLAttribute) as? URL
    }

    static func missing(in path: [AXUIElement], at point: CGPoint, isBrowser: (pid_t) -> Bool) throws -> ChromeCapture? {
        guard let hit = path.first, let role = hit.role, let pid = hit.pid, isBrowser(pid) else { return nil }
        if role == kAXScrollAreaRole { return ChromeCapture(pid: pid, need: .document) }

        guard path.contains(where: { $0.role == "AXWebArea" }) else { return nil }
        if role == kAXStaticTextRole || CapturePage.isField(path), hit.frame?.contains(point) == true,
           let text = try hit.checkedValue(kAXValueAttribute) as? String,
           let first = text.rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines.inverted),
           try hit.checkedBounds(for: NSRange(first, in: text)) == nil {
            return ChromeCapture(pid: pid, need: .positions)
        }
        return ChromeCapture(pid: pid, need: .element)
    }

    /// A selection, or a question and its answer, can be read without positions, but not highlighted. Chrome needs about two
    /// seconds for them.
    static func requestPositions(of passage: Passage, isBrowser: (pid_t) -> Bool = isBrowser, request: (ChromeCapture) async -> Void) async {
        guard passage.isSelection || passage.sources.first?.attribute == kAXTitleAttribute,
              let source = passage.sources.first(where: { $0.attribute != kAXTitleAttribute }), let pid = source.element.pid, isBrowser(pid),
              (try? CaptureAccessibility.unprotectedPath(from: source.element)) != nil,
              source.element.bounds(for: source.own(CapturePage.visible(source.part(source.spoken), in: source.text as NSString))) == nil
        else { return }
        await request(ChromeCapture(pid: pid, need: .positions))
    }

    func request() -> AXError {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.2)
        switch need {
        case .focus, .answer, .document, .element:
            var role: CFTypeRef?
            return AXUIElementCopyAttributeValue(app, kAXRoleAttribute as CFString, &role)
        case .positions:
            guard let attribute = Self.positionsAttribute(of: pid) else { return .invalidUIElement }
            return AXUIElementSetAttributeValue(app, attribute as CFString, kCFBooleanTrue)
        }
    }
}

extension CaptureWorker {
    /// Chrome starts its two seconds again with each request, so don't ask for a second reading of the selection meanwhile.
    func requestPositions(_ chrome: ChromeCapture, request: (ChromeCapture) -> AXError = { $0.request() }, now: ContinuousClock.Instant = .now) {
        if let last = positionRequests[chrome.pid], now - last < .seconds(3) { return }
        if [.success, .notImplemented, .attributeUnsupported].contains(request(chrome)) { positionRequests[chrome.pid] = now }
    }

    /// Each attempt starts from scratch, including trust, selection and protection.
    /// No AX element survives a suspension.
    func accessibility(read: (ChromeCapture?) -> CaptureAccessibility.Attempt,
                       browser: () async -> pid_t? = { nil },
                       request: (ChromeCapture) -> AXError = { $0.request() },
                       now: () -> ContinuousClock.Instant = { .now },
                       wait: (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) async -> CaptureResult {
        var previous: ChromeCapture?
        var documentDelays: [Duration] = [80, 150, 300, 600, 900, 1000].map { .milliseconds($0) }
        var checkpoints: [Duration] = [.milliseconds(150), .milliseconds(2100), .milliseconds(2350), .milliseconds(2800), .milliseconds(4000)]
        var requested: ContinuousClock.Instant?
        while !Task.isCancelled {
            let attempt = read(previous)
            guard !Task.isCancelled else { return .blocked }
            let chrome: ChromeCapture
            switch attempt {
            case .complete(.pointAccessDenied):
                // Chrome can refuse for a moment while it prepares a page.
                guard !documentDelays.isEmpty, let pid = await browser() else { return .pointAccessDenied }
                chrome = ChromeCapture(pid: pid, need: .answer, pointed: previous?.pointed ?? pid, page: previous?.page)
            case .complete(let result): return result
            case .pending(let target): chrome = target
            }

            let delay: Duration
            switch chrome.need {
            case .element:
                // At a new position, Chrome first answers with any element whose frame contains it, such as
                // the next part of a wrapped paragraph. Then it looks up the right one.
                guard previous?.need != .element else { return .unavailable }
                delay = .milliseconds(80)
            case .focus, .answer, .document:
                guard !documentDelays.isEmpty else {
                    return chrome.refused ? .pointAccessDenied : chrome.need == .document ? .unavailable : .blocked
                }
                if previous?.pid != chrome.pid || previous?.need == .answer {
                    let status = request(chrome)
                    if status == .apiDisabled, chrome.need != .answer { return .pointAccessDenied }
                    guard [.success, .cannotComplete, .apiDisabled].contains(status) else { return .blocked }
                }
                delay = documentDelays.removeFirst()
            case .positions:
                // Chrome enables inline text boxes two seconds after the last request.
                // Keep the start time across cancelled hovers. Let a later read recover
                // if another accessibility client has since disabled the mode.
                let time = now()
                // Don't wait again for every hover over a page that never gets positions.
                if let unanswered, unanswered.chrome == chrome, time - unanswered.time < .seconds(10) { return .unavailable }
                // After three seconds, Chrome had its time. Text without positions then needs a wait of its own.
                if requested == nil, let last = positionRequests[chrome.pid], time - last < .seconds(3) { requested = last }
                let started = requested ?? time
                if requested == nil {
                    let status = request(chrome)
                    if status == .apiDisabled { return .pointAccessDenied }
                    // Chrome 159 returns notImplemented after accepting this request.
                    // Only a fresh hit with real bounds establishes readiness.
                    guard status == .success || status == .notImplemented || status == .attributeUnsupported
                    else { return .blocked }
                    positionRequests[chrome.pid] = started
                    requested = started
                }
                let elapsed = time - started
                checkpoints.removeAll { $0 <= elapsed }
                guard !checkpoints.isEmpty else {
                    unanswered = (chrome, time)
                    return .unavailable
                }
                delay = checkpoints.removeFirst() - elapsed
            }
            previous = chrome
            do { try await wait(delay) } catch { return .blocked }
        }
        return .blocked
    }
}
