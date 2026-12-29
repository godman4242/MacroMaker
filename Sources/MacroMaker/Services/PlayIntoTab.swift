import AppKit
import Foundation

/// Plays a recorded macro into ONE browser tab, in the background, using the bridge
/// extension's `chrome.debugger` input — so events are real (`isTrusted: true`) and the
/// tab does not need to be in front.
///
/// Playback runs on the player's worker thread and is synchronous, so this offers a
/// blocking call with its own run loop wait — mirroring `MacroPlayer.PlayIntoApp`.
final class PlayIntoTab: MacroPlayer.PlayTarget, @unchecked Sendable {
    let tabID: Int
    private let server: BrowserBridgeServer

    /// Anchored steps recorded in a Mac app must never shift a tab's own coordinates.
    var bundleID: String { "tab:\(tabID)" }

    init(tabID: Int, server: BrowserBridgeServer) {
        self.tabID = tabID
        self.server = server
    }

    /// The current viewport geometry of the tab, fetched once so screen points recorded in
    /// the macro can be converted into the page's own coordinates.
    struct Geometry: Sendable {
        /// The tab's content origin on screen (window origin + chrome/toolbar height).
        let screenOriginX: Double
        let screenOriginY: Double
        let dpr: Double
    }

    /// Converts a recorded SCREEN point into the page's viewport coordinate space.
    /// Pure and tested; `nil` when the point falls outside the visible page.
    static func viewportPoint(screenX: Double, screenY: Double,
                              originX: Double, originY: Double,
                              dpr: Double, width: Double, height: Double) -> (x: Double, y: Double)? {
        let scale = dpr > 0 ? dpr : 1
        let x = (screenX - originX) / scale
        let y = (screenY - originY) / scale
        guard x >= 0, y >= 0, x < width, y < height else { return nil }
        return (x, y)
    }

    private func geometry() throws -> Geometry {
        let reply = try server.sendSync("geometry", ["tabId": tabID])
        let object = (try? JSONSerialization.jsonObject(with: Data(reply.raw.utf8)) as? [String: Any]) ?? [:]
        return Geometry(
            screenOriginX: object["screenOriginX"] as? Double ?? 0,
            screenOriginY: object["screenOriginY"] as? Double ?? 0,
            dpr: object["dpr"] as? Double ?? 1
        )
    }

    /// One mouse transition at a recorded screen point.
    @discardableResult
    func mouse(_ button: MouseButton, down: Bool, at point: CGPoint, clickCount: Int = 1,
               flags: CGEventFlags = []) -> Bool {
        let geo = (try? geometry()) ?? Geometry(screenOriginX: 0, screenOriginY: 0, dpr: 1)
        guard let local = Self.viewportPoint(screenX: point.x, screenY: point.y,
                                             originX: geo.screenOriginX, originY: geo.screenOriginY,
                                             dpr: geo.dpr, width: .greatestFiniteMagnitude,
                                             height: .greatestFiniteMagnitude) else { return false }
        let name: String
        switch button {
        case .left: name = "left"
        case .right: name = "right"
        case .middle: name = "middle"
        }
        let command = down ? "mouseDown" : "mouseUp"
        let arguments: [String: Any] = ["tabId": self.tabID, "x": local.x, "y": local.y, "button": name]
        return (try? server.sendSync(command, arguments)) != nil
    }

    /// One key transition (or typed text) into the tab.
    @discardableResult
    func key(_ code: CGKeyCode, text: String?, down: Bool = true, flags: CGEventFlags = [],
             isRepeat: Bool = false) -> Bool {
        // Typed text is inserted whole — the recorder merges runs of characters into one
        // event, and per-character CDP key events would lose the text on non-ASCII input.
        if let text, !text.isEmpty, down {
            return typeText(text)
        }
        let keyCode = code
        let arguments: [String: Any] = [
            "tabId": self.tabID,
            "key": Self.name(for: keyCode),
            "code": Self.code(for: Int(keyCode)),
            "virtualKeyCode": Int(keyCode),
            "modifiers": 0,
            "down": down
        ]
        return (try? server.sendSync("key", arguments)) != nil
    }

    /// A DOM `key` value for a CGKeyCode (CDP wants both `key` and `code`).
    static func name(for keyCode: CGKeyCode) -> String {
        switch Int(keyCode) {
        case 36: return "Enter"
        case 48: return "Tab"
        case 49: return " "
        case 51: return "Backspace"
        case 53: return "Escape"
        case 123: return "ArrowLeft"
        case 124: return "ArrowRight"
        case 125: return "ArrowDown"
        case 126: return "ArrowUp"
        default:
            if let letter = letters[Int(keyCode)] { return letter.lowercased() }
            if let digit = digits[Int(keyCode)] { return "\(digit)" }
            return "Unidentified\(keyCode)"
        }
    }

    /// Types literal text into the tab.
    @discardableResult
    func typeText(_ text: String) -> Bool {
        (try? server.sendSync("text", ["tabId": tabID, "text": text])) != nil
    }

    @discardableResult
    func scroll(deltaY: Double, at point: CGPoint) -> Bool {
        let geo = (try? geometry()) ?? Geometry(screenOriginX: 0, screenOriginY: 0, dpr: 1)
        guard let local = Self.viewportPoint(screenX: point.x, screenY: point.y,
                                             originX: geo.screenOriginX, originY: geo.screenOriginY,
                                             dpr: geo.dpr, width: .greatestFiniteMagnitude,
                                             height: .greatestFiniteMagnitude) else { return false }
        let arguments: [String: Any] = ["tabId": self.tabID, "x": local.x, "y": local.y, "deltaX": 0, "deltaY": deltaY]
        return (try? server.sendSync("scroll", arguments)) != nil
    }

    /// A CGKeyCode name for the CDP `code` field. Only the keys a macro can record are named.
    static func code(for keyCode: Int) -> String {
        switch keyCode {
        case 36: return "Enter"
        case 48: return "Tab"
        case 49: return "Space"
        case 51: return "Backspace"
        case 53: return "Escape"
        case 123: return "ArrowLeft"
        case 124: return "ArrowRight"
        case 125: return "ArrowDown"
        case 126: return "ArrowUp"
        default:
            // Letter/number keys map to a physical code like "KeyA" or "Digit1".
            if let letter = letters[keyCode] { return "Key" + letter }
            if let digit = digits[keyCode] { return "Digit\(digit)" }
            return "Unidentified\(keyCode)"
        }
    }

    private static let letters: [Int: String] = [
        0: "A", 11: "B", 8: "C", 2: "D", 14: "E", 3: "F", 5: "G", 4: "H", 34: "I", 38: "J",
        40: "K", 37: "L", 46: "M", 45: "N", 31: "O", 35: "P", 12: "Q", 15: "R", 1: "S",
        17: "T", 32: "U", 9: "V", 13: "W", 7: "X", 16: "Y", 6: "Z"
    ]

    private static let digits: [Int: Int] = [
        29: 0, 18: 1, 19: 2, 20: 3, 21: 4, 23: 5, 22: 6, 26: 7, 28: 8, 25: 9
    ]
}
