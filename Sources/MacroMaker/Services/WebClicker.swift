import AppKit

/// Clicks an element inside a browser tab by injecting JavaScript — the tab can be in the
/// background and the user can be working in another app.
@MainActor @Observable
final class WebClicker {
    enum Status: Equatable {
        case idle
        case success(String)
        case warning(String)
        case error(String)
    }

    nonisolated static let minimumIntervalMs: Double = 100
    /// The bound the interval field already enforces, hoisted so the run path enforces it too.
    /// Only the UI clamped it, so a value from an imported profile or a corrupted defaults blob
    /// reached `Duration.milliseconds(_:)` unchecked — above ~1.7e23 that call traps (measured:
    /// exit 133, "Overflow in multiplication"), killing the app.
    nonisolated static let maximumIntervalMs: Double = 3_600_000
    private static let storageKey = "webTarget"

    var settings = Persistence.load(WebTargetSettings.self, key: WebClicker.storageKey) ?? WebTargetSettings() {
        didSet { Persistence.save(settings, key: Self.storageKey) }
    }

    let session = RunSession()
    private(set) var clickCount = 0
    private(set) var status: Status = .idle
    private(set) var tabs: [BrowserTab] = []
    private(set) var tabsError: String?

    @ObservationIgnored private let scripting = BrowserScripting()
    @ObservationIgnored private var isTicking = false
    /// The loopback server the Macro Maker Bridge browser extension connects to.
    /// Trusted input (real clicks/keys, `isTrusted: true`) goes through here.
    @ObservationIgnored let bridge = BrowserBridgeServer()
    /// The tab id the current trusted run is pinned to (resolved once at start).
    @ObservationIgnored private var trustedTabID: Int?
    /// Bridge connection state, surfaced in the view.
    private(set) var bridgeConnected = false

    private struct Target {
        let browser: Browser
        let urlMatch: String
        let script: String
        let intervalMs: Double

        init(_ s: WebTargetSettings) {
            browser = s.browser
            urlMatch = s.urlMatch.trimmingCharacters(in: .whitespacesAndNewlines)
            script = WebClickScript.javaScript(for: s.locator)
            intervalMs = s.intervalMs.isFinite
                ? min(max(WebClicker.minimumIntervalMs, s.intervalMs), WebClicker.maximumIntervalMs)
                : WebClicker.minimumIntervalMs
        }
    }

    /// Why the current settings can't start, if they can't.
    var problem: String? {
        if settings.urlMatch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Enter the URL (or part of it) of the tab to click in."
        }
        switch settings.locatorKind {
        case .css where settings.cssSelector.trimmingCharacters(in: .whitespaces).isEmpty:
            return "Enter a CSS selector, e.g. #buy-button or button.primary."
        case .xpath where settings.xpath.trimmingCharacters(in: .whitespaces).isEmpty:
            return "Enter an XPath, e.g. //button[text()='Buy']."
        case .coordinates where !settings.x.isFinite || !settings.y.isFinite:
            return "Enter valid page coordinates."
        default:
            break
        }
        if settings.trustedInput && !bridge.isConnected {
            return "Trusted input needs the Macro Maker Bridge extension connected — see Setup below."
        }
        return nil
    }

    func toggle(_ trigger: StartTrigger) {
        if session.phase.isActive {
            session.stop()
            return
        }
        if let problem {
            status = .error(problem)
            NSSound.beep()
            return
        }
        let target = Target(settings)
        // No countdown: injected clicks don't depend on the cursor or keyboard focus.
        session.start(withCountdown: false) { [weak self] token in
            guard let self else { return nil }
            clickCount = 0
            trustedTabID = nil
            status = .idle
            let task = Task { [weak self] in
                let clock = ContinuousClock()
                var deadline = clock.now
                while !Task.isCancelled {
                    guard let self else { return }
                    guard await tick(target) else {
                        session.finish(token)
                        return
                    }
                    deadline += .milliseconds(target.intervalMs)
                    if deadline < clock.now { deadline = clock.now }
                    try? await Task.sleep(until: deadline, clock: clock)
                }
            }
            return { task.cancel() }
        }
    }

    /// Clicks once without starting a run — for checking the selector.
    func testClick() {
        let target = Target(settings)
        Task { [weak self] in
            guard let self else { return }
            if let problem {
                status = .error(problem)
                return
            }
            _ = await tick(target)
        }
    }

    /// Starts the loopback server and refreshes the connection flag. Call once at launch.
    func startBridge() {
        bridge.start()
        bridgeConnected = bridge.isConnected
    }

    /// Where the bundled bridge extension lives, copied out of the app so the browser can
    /// load it unpacked from a path that does not change between app updates.
    static var extensionFolder: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return support.appendingPathComponent("Macro Maker/BrowserExtension", isDirectory: true)
    }

    /// Copies the extension shipped inside the app bundle to a stable folder and opens it in
    /// Finder so the user can "Load unpacked" it.
    func revealExtensionFolder() {
        let fm = FileManager.default
        let destination = Self.extensionFolder
        if let source = Bundle.main.url(forResource: "BrowserExtension", withExtension: nil) {
            try? fm.createDirectory(at: destination.deletingLastPathComponent(),
                                    withIntermediateDirectories: true)
            if fm.fileExists(atPath: destination.path) { try? fm.removeItem(at: destination) }
            try? fm.copyItem(at: source, to: destination)
        }
        if !fm.fileExists(atPath: destination.path) {
            try? fm.createDirectory(at: destination, withIntermediateDirectories: true)
        }
        NSWorkspace.shared.activateFileViewerSelecting([destination])
    }

    /// Re-reads the bridge connection flag (the view's Refresh button).
    func refreshBridge() {
        bridgeConnected = bridge.isConnected
    }

    /// Lists the browser's open tabs through the bridge (trusted mode's picker).
    func loadBridgeTabs() {
        Task { [weak self] in
            guard let self else { return }
            bridgeConnected = bridge.isConnected
            guard bridge.isConnected else {
                tabs = []
                tabsError = "The Macro Maker Bridge extension isn't connected. See Setup below."
                return
            }
            do {
                let remote = try await bridge.tabs()
                tabs = remote.map { BrowserTab(id: $0.tabId, url: $0.url, title: $0.title) }
                tabsError = tabs.isEmpty ? "No open tabs found." : nil
            } catch {
                tabs = []
                tabsError = error.localizedDescription
            }
        }
    }

    func loadTabs() {
        do {
            tabs = try scripting.openTabs(in: settings.browser)
            tabsError = tabs.isEmpty ? "No open tabs in \(settings.browser.displayName)." : nil
        } catch {
            tabs = []
            tabsError = error.localizedDescription
        }
    }

    /// Runs one click. Returns whether a run should keep going.
    @discardableResult
    private func tick(_ target: Target) async -> Bool {
        // AppleScript can spin the run loop while waiting; never overlap two clicks.
        guard !isTicking else { return true }
        isTicking = true
        defer { isTicking = false }
        if settings.trustedInput { return await trustedTick(target) }
        do {
            let raw = try scripting.runJavaScript(target.script, inTabMatching: target.urlMatch, browser: target.browser)
            guard let result = WebClickScript.decodeResult(raw) else {
                status = .error("Unexpected response from the page: \(raw.prefix(80))")
                return false
            }
            if result.ok {
                clickCount += 1
                status = .success(result.description)
                return true
            }
            // A missing element may appear later (page still loading), so keep trying.
            status = result.isElementMissing ? .warning(result.description) : .error(result.description)
            return result.isElementMissing
        } catch {
            status = .error(error.localizedDescription)
            return false
        }
    }

    // MARK: - Trusted input (real browser events via the extension bridge)

    /// One click delivered as a REAL event through chrome.debugger, so `isTrusted` is true
    /// and the tab does not need to be in front.
    @discardableResult
    private func trustedTick(_ target: Target) async -> Bool {
        bridgeConnected = bridge.isConnected
        do {
            let tabID = try await resolveTrustedTab()
            let point = try await resolvePoint(tabID: tabID)
            try await bridge.click(tabId: tabID, x: point.x, y: point.y)
            clickCount += 1
            status = .success("Clicked \(point.describe) (real click, tab in background)")
            return true
        } catch let error as BridgeError {
            switch error {
            case let .browserError(message) where message == "not-found":
                status = .warning("No element matches — check the selector, or the page may still be loading.")
                return true
            default:
                status = .error(error.localizedDescription)
                return false
            }
        } catch {
            status = .error(error.localizedDescription)
            return false
        }
    }

    /// Finds the tab once per run and pins to it, so a run can't drift between tabs.
    private func resolveTrustedTab() async throws -> Int {
        if let trustedTabID { return trustedTabID }
        let tabs = try await bridge.tabs()
        guard let match = TabMatcher.match(tabs, urlFragment: settings.urlMatch) else {
            throw BridgeError.browserError("No open tab's URL contains “\(settings.urlMatch)”. Open the page first, then start again.")
        }
        trustedTabID = match.tabId
        try await bridge.attach(tabId: match.tabId)
        return match.tabId
    }

    struct TrustedPoint {
        let x: Double
        let y: Double
        let describe: String
    }

    /// Where in the tab to click: page coordinates directly, or the centre of the element
    /// the CSS selector / XPath resolves to (measured inside the page).
    private func resolvePoint(tabID: Int) async throws -> TrustedPoint {
        switch settings.locatorKind {
        case .coordinates:
            return TrustedPoint(x: settings.x, y: settings.y,
                                describe: "at (\(Int(settings.x)), \(Int(settings.y)))")
        case .css, .xpath:
            let kind = settings.locatorKind == .css ? "css" : "xpath"
            let value = settings.locatorKind == .css ? settings.cssSelector : settings.xpath
            let reply = try await bridge.send("locate", ["tabId": tabID, "kind": kind, "value": value])
            let object = (try? JSONSerialization.jsonObject(with: Data(reply.raw.utf8)) as? [String: Any]) ?? [:]
            guard let box = object["box"] as? [String: Any],
                  let x = box["x"] as? Double, let y = box["y"] as? Double else {
                throw BridgeError.browserError("not-found")
            }
            let tag = box["tag"] as? String ?? "element"
            let text = box["text"] as? String ?? ""
            let name = text.isEmpty ? "" : " “\(text)”"
            return TrustedPoint(x: x, y: y, describe: "<\(tag)>\(name)")
        }
    }
}
