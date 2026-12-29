import Foundation
import Network

/// One open tab reported by the browser extension.
struct BridgeTab: Equatable, Sendable, Identifiable {
    let tabId: Int
    let url: String
    let title: String
    let active: Bool

    var id: Int { tabId }
}

/// Transport seam: the bridge talks to the extension through this, so the request/response
/// plumbing can be tested without a real socket or a browser.
protocol BridgeTransport: AnyObject, Sendable {
    /// Whether an extension is connected.
    var isConnected: Bool { get }
}

enum BridgeError: LocalizedError, Equatable {
    case notConnected
    case timedOut
    case browserError(String)
    case badReply

    var errorDescription: String? {
        switch self {
        case .notConnected:
            return "The Macro Maker Bridge extension isn't connected. Open Brave/Chrome, then click the Macro Maker Bridge icon (see Setup in the Web Target tab)."
        case .timedOut:
            return "The browser didn't answer in time. Is a dialog open in the tab?"
        case let .browserError(message):
            return message
        case .badReply:
            return "The browser sent a reply Macro Maker couldn't read."
        }
    }
}

/// A reply from the extension. Kept as Sendable primitives so it can cross the queue.
struct BridgeReply: Sendable {
    let ok: Bool
    let error: String?
    let raw: String
}

/// Picks the tab the user means by matching a URL fragment (a case-insensitive substring).
/// Pure and tested.
enum TabMatcher {
    static func match(_ tabs: [BridgeTab], urlFragment: String) -> BridgeTab? {
        let needle = urlFragment.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return nil }
        let matches = tabs.filter { $0.url.lowercased().contains(needle) }
        // Prefer the tab the user is looking at when duplicates exist.
        return matches.first(where: { $0.active }) ?? matches.first
    }
}

/// A loopback WebSocket server that speaks to the Macro Maker Bridge extension.
///
/// The handshake is done by hand (see `WebSocketHandshake`) so the `Origin` header can be
/// checked: only a browser extension may drive the bridge, never a web page.
final class BrowserBridgeServer: NSObject, @unchecked Sendable {
    static let port: UInt16 = 47911

    private let queue = DispatchQueue(label: "macromaker.bridge")
    private var listener: NWListener?
    private var connection: NWConnection?
    private var connected = false

    private var nextID = 0
    private var pending: [Int: CheckedContinuation<BridgeReply, Error>] = [:]
    /// Blocking waiters (the macro player runs on a synchronous worker thread).
    private var syncWaiters: [Int: (BridgeReply) -> Void] = [:]
    /// Bytes received but not yet parsed into a frame.
    private var buffer = Data()
    /// True once the WebSocket handshake for the current connection has completed.
    private var upgraded = false

    private(set) var lastRefusal: String?

    var isConnected: Bool { queue.sync { connected } }

    func start() {
        queue.async { [weak self] in self?.startLocked() }
    }

    private func startLocked() {
        guard listener == nil else { return }
        let params = NWParameters.tcp
        // The port must be reusable: a listener that was just cancelled can still hold the
        // address for a moment, and a restart should not silently lose the bridge.
        params.allowLocalEndpointReuse = true
        guard let listener = try? NWListener(using: params, on: NWEndpoint.Port(rawValue: Self.port)!) else { return }
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        listener.start(queue: queue)
    }

    private func accept(_ connection: NWConnection) {
        self.connection?.cancel()
        self.connection = connection
        self.buffer = Data()
        self.upgraded = false
        connection.start(queue: queue)
        receiveLoop(on: connection)
    }

    private func receiveLoop(on connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                self.buffer.append(data)
                self.processBuffer(on: connection)
            }
            if error != nil || isComplete {
                connection.cancel()
                if self.connection === connection {
                    self.connection = nil
                    self.upgraded = false
                    self.failAll()
                }
                return
            }
            self.receiveLoop(on: connection)
        }
    }

    private func processBuffer(on connection: NWConnection) {
        if !upgraded {
            guard let headerEnd = buffer.range(of: Data("\r\n\r\n".utf8)) else { return }
            let headerData = Data(buffer[..<headerEnd.lowerBound])
            guard let request = WebSocketHandshake.parse(headerData) else {
                connection.cancel()
                return
            }
            guard let response = WebSocketHandshake.response(for: request) else {
                // Refuse: a non-extension Origin tried to drive the browser.
                queue.async { self.lastRefusal = request.headers["origin"] ?? "(no Origin)" }
                connection.cancel()
                if self.connection === connection {
                    self.connection = nil
                    self.upgraded = false
                    self.failAll()
                }
                return
            }
            connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in })
            // Rebase the leftover bytes into a fresh Data so indices start at zero.
            buffer = Data(buffer[headerEnd.upperBound...])
            upgraded = true
            queue.async { self.connected = true }
        }
        // Parse as many complete frames as are buffered.
        while let decoded = WebSocketFrame.decode(buffer) {
            let message = decoded.message
            buffer = Data(buffer.dropFirst(decoded.consumed))
            switch message.opcode {
            case WebSocketFrame.Opcode.close.rawValue:
                connection.cancel()
                return
            case WebSocketFrame.Opcode.ping.rawValue:
                sendRaw(WebSocketFrame.encode(message.payload, opcode: .pong), on: connection)
            case WebSocketFrame.Opcode.text.rawValue:
                if let text = String(data: message.payload, encoding: .utf8) {
                    handleIncoming(text)
                }
            default:
                break
            }
        }
    }

    private func handleIncoming(_ text: String) {
        guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { return }
        if let type = object["type"] as? String {
            if type == "hello" { queue.async { self.connected = true } }
            return
        }
        guard let id = object["id"] as? Int else { return }
        let reply = BridgeReply(ok: object["ok"] as? Bool ?? true,
                                error: object["error"] as? String,
                                raw: text)
        queue.async {
            if let waiter = self.syncWaiters.removeValue(forKey: id) {
                waiter(reply)
                return
            }
            let continuation = self.pending.removeValue(forKey: id)
            continuation?.resume(returning: reply)
        }
    }

    private func failAll() {
        queue.async {
            self.connected = false
            let values = Array(self.pending.values)
            self.pending.removeAll()
            for c in values { c.resume(throwing: BridgeError.notConnected) }
            let waiting = Array(self.syncWaiters.values)
            self.syncWaiters.removeAll()
            for w in waiting {
                w(BridgeReply(ok: false, error: "not connected", raw: ""))
            }
        }
    }

    func send(_ command: String, _ arguments: [String: Any] = [:]) async throws -> BridgeReply {
        guard isConnected else { throw BridgeError.notConnected }
        let id: Int = queue.sync {
            nextID += 1
            return nextID
        }
        var message = arguments
        message["id"] = id
        message["cmd"] = command
        let data = try JSONSerialization.data(withJSONObject: message)

        let reply: BridgeReply = try await withCheckedThrowingContinuation { continuation in
            queue.async {
                self.pending[id] = continuation
                self.sendRaw(WebSocketFrame.encode(data, opcode: .text), on: self.connection)
                self.queue.asyncAfter(deadline: .now() + 10) {
                    if let stale = self.pending.removeValue(forKey: id) {
                        stale.resume(throwing: BridgeError.timedOut)
                    }
                }
            }
        }
        if !reply.ok {
            throw BridgeError.browserError(reply.error ?? "The browser refused the command.")
        }
        return reply
    }

    /// A blocking send for the macro player's synchronous worker thread.
    /// Bounded by the same 10 s timeout as the async path, so it can never hang.
    func sendSync(_ command: String, _ arguments: [String: Any] = [:]) throws -> BridgeReply {
        guard isConnected else { throw BridgeError.notConnected }
        let id: Int = queue.sync {
            nextID += 1
            return nextID
        }
        var message = arguments
        message["id"] = id
        message["cmd"] = command
        let data = try JSONSerialization.data(withJSONObject: message)

        final class Box: @unchecked Sendable { var value: BridgeReply? }
        let box = Box()
        let semaphore = DispatchSemaphore(value: 0)

        queue.async {
            self.syncWaiters[id] = { reply in
                box.value = reply
                semaphore.signal()
            }
            self.sendRaw(WebSocketFrame.encode(data, opcode: .text), on: self.connection)
            self.queue.asyncAfter(deadline: .now() + 10) {
                if let waiter = self.syncWaiters.removeValue(forKey: id) {
                    waiter(BridgeReply(ok: false, error: "timed out", raw: ""))
                }
            }
        }
        semaphore.wait()
        guard let reply = box.value else { throw BridgeError.timedOut }
        if !reply.ok {
            if reply.error == "timed out" { throw BridgeError.timedOut }
            throw BridgeError.browserError(reply.error ?? "The browser refused the command.")
        }
        return reply
    }

    private func sendRaw(_ data: Data, on connection: NWConnection?) {
        connection?.send(content: data, completion: .contentProcessed { _ in })
    }

    // MARK: - Typed helpers

    func tabs() async throws -> [BridgeTab] {
        let reply = try await send("tabs", [:])
        let object = (try? JSONSerialization.jsonObject(with: Data(reply.raw.utf8)) as? [String: Any]) ?? [:]
        let raw = object["tabs"] as? [[String: Any]] ?? []
        return raw.compactMap { dict in
            guard let tabId = dict["tabId"] as? Int else { return nil }
            return BridgeTab(tabId: tabId,
                             url: dict["url"] as? String ?? "",
                             title: dict["title"] as? String ?? "",
                             active: dict["active"] as? Bool ?? false)
        }
    }

    func click(tabId: Int, x: Double, y: Double, button: String = "left") async throws {
        _ = try await send("click", ["tabId": tabId, "x": x, "y": y, "button": button])
    }

    func key(tabId: Int, key: String, code: String, virtualKeyCode: Int, modifiers: Int) async throws {
        _ = try await send("key", [
            "tabId": tabId, "key": key, "code": code,
            "virtualKeyCode": virtualKeyCode, "modifiers": modifiers
        ])
    }

    func typeText(tabId: Int, text: String) async throws {
        _ = try await send("text", ["tabId": tabId, "text": text])
    }

    func scroll(tabId: Int, x: Double, y: Double, deltaX: Double, deltaY: Double) async throws {
        _ = try await send("scroll", ["tabId": tabId, "x": x, "y": y, "deltaX": deltaX, "deltaY": deltaY])
    }

    /// Reads a JavaScript expression's value out of the tab (used to verify a click landed).
    func probe(tabId: Int, expression: String) async throws -> String {
        let reply = try await send("probe", ["tabId": tabId, "expression": expression])
        let object = (try? JSONSerialization.jsonObject(with: Data(reply.raw.utf8)) as? [String: Any]) ?? [:]
        if let value = object["value"] as? String { return value }
        if let exists = object["value"] { return "\(exists)" }
        return ""
    }

    func attach(tabId: Int) async throws {
        _ = try await send("attach", ["tabId": tabId])
    }

    func detach(tabId: Int) async throws {
        _ = try await send("detach", ["tabId": tabId])
    }

    func stop() {
        connection?.cancel()
        listener?.cancel()
        listener = nil
        failAll()
    }
}
