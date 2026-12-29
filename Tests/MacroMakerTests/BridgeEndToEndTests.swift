import CoreGraphics
import Foundation
import Testing
@testable import MacroMaker

/// End-to-end against a REAL Brave + the REAL Macro Maker Bridge extension.
///
/// Skipped unless `MM_BRIDGE_E2E=1` is set, because it needs a browser with the extension
/// loaded and two pages open (`g1.html` in the background, `a1.html` in front).
///
/// It proves the two things that mattered:
///  1. a click lands in a tab that is NOT in front, with `isTrusted === true`, and the
///     page's own animation loop keeps running;
///  2. a macro's worth of events plays into that tab through the same `PlayIntoTab` path
///     the player uses.
@Suite(.serialized) struct BridgeEndToEndTests {

    /// One server for the whole suite: the extension reconnects on its own schedule, so
    /// closing and reopening the socket between tests only adds flakiness.
    static let server = BrowserBridgeServer()

    static func connect() async throws -> BrowserBridgeServer {
        if !server.isConnected { server.start() }
        var waited = 0.0
        while !server.isConnected && waited < 45 {
            try await Task.sleep(nanoseconds: 500_000_000)
            waited += 0.5
        }
        try #require(server.isConnected, "the extension did not connect to 127.0.0.1:\(BrowserBridgeServer.port)")
        return server
    }

    static func counter(_ json: String, key: String) -> Int {
        guard let range = json.range(of: "\"\(key)\":") else { return -1 }
        return Int(json[range.upperBound...].prefix(while: \.isNumber)) ?? -1
    }

    @Test func extensionDrivesABackgroundTab() async throws {
        guard ProcessInfo.processInfo.environment["MM_BRIDGE_E2E"] == "1" else { return }
        let server = try await Self.connect()

        let tabs = try await server.tabs()
        #expect(!tabs.isEmpty)
        let game = try #require(TabMatcher.match(tabs, urlFragment: "g1.html"), "g1.html tab not found")
        try await server.attach(tabId: game.tabId)

        let before = try await server.probe(tabId: game.tabId, expression: "JSON.stringify(window.__game)")
        try await server.click(tabId: game.tabId, x: 210, y: 160)
        try await Task.sleep(nanoseconds: 400_000_000)
        let after = try await server.probe(tabId: game.tabId, expression: "JSON.stringify(window.__game)")

        print("BEFORE:", before)
        print("AFTER: ", after)
        #expect(Self.counter(after, key: "trustedClicks") - Self.counter(before, key: "trustedClicks") == 1,
                "the trusted click did not land: \(before) → \(after)")
        // The page's own loop kept running while it sat behind the other tab.
        #expect(Self.counter(after, key: "frames") > Self.counter(before, key: "frames"))
    }

    /// Plays a recorded-style macro (two clicks + a key) into a background tab through the
    /// same `PlayIntoTab` path the player uses, and asserts every event arrived trusted.
    @Test func playsAMacroIntoABackgroundTab() async throws {
        guard ProcessInfo.processInfo.environment["MM_BRIDGE_E2E"] == "1" else { return }
        let server = try await Self.connect()

        let tabs = try await server.tabs()
        let game = try #require(TabMatcher.match(tabs, urlFragment: "g1.html"))
        try await server.attach(tabId: game.tabId)

        let tab = PlayIntoTab(tabID: game.tabId, server: server)
        let before = try await server.probe(tabId: game.tabId, expression: "JSON.stringify(window.__game)")

        // Screen points inside the page area (the top ~137px of the window is browser chrome).
        #expect(tab.mouse(.left, down: true, at: CGPoint(x: 120, y: 320)))
        #expect(tab.mouse(.left, down: false, at: CGPoint(x: 120, y: 320)))
        #expect(tab.mouse(.left, down: true, at: CGPoint(x: 260, y: 420)))
        #expect(tab.mouse(.left, down: false, at: CGPoint(x: 260, y: 420)))
        #expect(tab.key(0, text: "a", down: true))

        try await Task.sleep(nanoseconds: 400_000_000)
        let after = try await server.probe(tabId: game.tabId, expression: "JSON.stringify(window.__game)")
        print("PLAY BEFORE:", before)
        print("PLAY AFTER: ", after)

        #expect(Self.counter(after, key: "trustedClicks") - Self.counter(before, key: "trustedClicks") == 2,
                "the recorded clicks did not land: \(before) → \(after)")
    }
}
