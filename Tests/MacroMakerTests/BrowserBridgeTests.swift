import Foundation
import Testing
@testable import MacroMaker

/// The bridge is the security boundary: a localhost socket that can drive the user's browser.
/// These tests pin the handshake, the Origin refusal, the frame codec and the tab match rule.
@Suite struct BrowserBridgeTests {

    // MARK: - Handshake parsing

    @Test func parsesAnUpgradeRequest() throws {
        let raw = "GET / HTTP/1.1\r\nHost: 127.0.0.1:47911\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nOrigin: chrome-extension://abcdefghijklmnop\r\n\r\n"
        let request = try #require(WebSocketHandshake.parse(Data(raw.utf8)))
        #expect(request.method == "GET")
        #expect(request.path == "/")
        #expect(request.headers["origin"] == "chrome-extension://abcdefghijklmnop")
        #expect(request.key == "dGhlIHNhbXBsZSBub25jZQ==")
    }

    @Test func requestWithoutAKeyIsNotAHandshake() {
        let raw = "GET / HTTP/1.1\r\nHost: x\r\n\r\n"
        #expect(WebSocketHandshake.parse(Data(raw.utf8)) == nil)
    }

    /// The RFC 6455 worked example: this exact key must produce this exact accept value.
    @Test func acceptKeyMatchesTheRFCExample() {
        #expect(WebSocketHandshake.acceptKey(for: "dGhlIHNhbXBsZSBub25jZQ==") == "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=")
    }

    // MARK: - Origin policy (the security boundary)

    @Test func anExtensionOriginIsAllowed() {
        #expect(WebSocketHandshake.isAllowed(origin: "chrome-extension://abcdef"))
        #expect(WebSocketHandshake.isAllowed(origin: "brave-extension://abcdef"))
    }

    /// A web page must never be able to drive the browser through this bridge.
    @Test func aWebPageOriginIsRefused() {
        #expect(!WebSocketHandshake.isAllowed(origin: "https://evil.example"))
        #expect(!WebSocketHandshake.isAllowed(origin: "http://localhost:3000"))
        #expect(!WebSocketHandshake.isAllowed(origin: "file://"))
        #expect(!WebSocketHandshake.isAllowed(origin: nil))
        #expect(!WebSocketHandshake.isAllowed(origin: ""))
    }

    @Test func responseIsRefusedWhenTheOriginIsAWebPage() throws {
        let raw = "GET / HTTP/1.1\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nOrigin: https://evil.example\r\n\r\n"
        let request = try #require(WebSocketHandshake.parse(Data(raw.utf8)))
        #expect(WebSocketHandshake.response(for: request) == nil)
    }

    @Test func responseIsIssuedForAnExtensionOrigin() throws {
        let raw = "GET / HTTP/1.1\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nOrigin: chrome-extension://abcdef\r\n\r\n"
        let request = try #require(WebSocketHandshake.parse(Data(raw.utf8)))
        let response = try #require(WebSocketHandshake.response(for: request))
        #expect(response.contains("101 Switching Protocols"))
        #expect(response.contains("Sec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo="))
    }

    // MARK: - Frame codec

    @Test func decodesAMaskedClientTextFrame() {
        // RFC 6455 §5.7: "Hello" masked with key 0x37 0xfa 0x21 0x3d.
        let frame: [UInt8] = [0x81, 0x85, 0x37, 0xfa, 0x21, 0x3d, 0x7f, 0x9f, 0x4d, 0x51, 0x58]
        let decoded = WebSocketFrame.decode(Data(frame))
        #expect(decoded?.message.opcode == WebSocketFrame.Opcode.text.rawValue)
        #expect(String(data: decoded!.message.payload, encoding: .utf8) == "Hello")
        #expect(decoded?.consumed == 11)
    }

    @Test func decodeReturnsNilForATruncatedFrame() {
        let frame: [UInt8] = [0x81, 0x82, 0x37, 0xfa] // header says 4 mask bytes, only 2 present
        #expect(WebSocketFrame.decode(Data(frame)) == nil)
    }

    @Test func encodeProducesAnUnmaskedServerFrameAndRoundTrips() {
        let payload = Data(#"{"id":1,"ok":true}"#.utf8)
        let encoded = WebSocketFrame.encode(payload, opcode: .text)
        // Server frames are never masked: the mask bit (0x80 of byte 1) must be clear.
        #expect(encoded[1] & 0x80 == 0)
        let decoded = WebSocketFrame.decode(encoded)
        #expect(decoded?.message.payload == payload)
        #expect(decoded?.consumed == encoded.count)
    }

    @Test func encodeUsesTheExtendedLengthForLongPayloads() {
        let payload = Data(repeating: 0x41, count: 300)
        let encoded = WebSocketFrame.encode(payload, opcode: .text)
        #expect(encoded[1] == 126)
        #expect(WebSocketFrame.decode(encoded)?.message.payload == payload)
    }

    // MARK: - Tab matching

    private func tab(_ id: Int, _ url: String, active: Bool = false) -> BridgeTab {
        BridgeTab(tabId: id, url: url, title: "", active: active)
    }

    @Test func matchesTheTabWhoseUrlContainsTheFragment() {
        let tabs = [tab(1, "https://www.youtube.com/watch?v=abc"),
                    tab(2, "https://www.roblox.com/games/123")]
        #expect(TabMatcher.match(tabs, urlFragment: "roblox.com")?.tabId == 2)
    }

    @Test func matchIsCaseInsensitiveAndTrimsWhitespace() {
        let tabs = [tab(1, "https://www.ROBLOX.com/games/1")]
        #expect(TabMatcher.match(tabs, urlFragment: "  roblox.COM  ")?.tabId == 1)
    }

    @Test func prefersTheActiveTabWhenDuplicatesMatch() {
        let tabs = [tab(1, "https://example.com/a", active: false),
                    tab(2, "https://example.com/b", active: true)]
        #expect(TabMatcher.match(tabs, urlFragment: "example.com")?.tabId == 2)
    }

    @Test func anEmptyFragmentMatchesNothing() {
        let tabs = [tab(1, "https://example.com")]
        #expect(TabMatcher.match(tabs, urlFragment: "   ") == nil)
        #expect(TabMatcher.match([], urlFragment: "example") == nil)
    }

    @Test func reportsNotConnectedBeforeAnyExtensionAttaches() {
        let server = BrowserBridgeServer()
        #expect(!server.isConnected)
    }
}
