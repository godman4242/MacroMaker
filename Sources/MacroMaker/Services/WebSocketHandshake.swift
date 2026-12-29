import Foundation
import CryptoKit

/// The WebSocket opening handshake, implemented by hand so the bridge can read and validate
/// the `Origin` header.
///
/// Why that matters: a WebSocket endpoint on 127.0.0.1 is reachable from any web page the
/// user visits. A page cannot forge `Origin` — the browser sets it — so requiring
/// `chrome-extension://…` is what stops an arbitrary site from driving the user's browser
/// through our extension. `NWProtocolWebSocket` performs the handshake internally and does
/// not surface the request headers, which is why this is done over a plain TCP connection.
enum WebSocketHandshake {
    static let magicGUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"

    struct Request: Equatable, Sendable {
        let method: String
        let path: String
        let headers: [String: String]
        let key: String
    }

    /// Parses the HTTP upgrade request. Header names are lowercased.
    static func parse(_ data: Data) -> Request? {
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        let lines = text.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else { return nil }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[line.startIndex..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if !name.isEmpty { headers[name] = value }
        }
        guard let key = headers["sec-websocket-key"], !key.isEmpty else { return nil }
        return Request(method: String(parts[0]), path: String(parts[1]), headers: headers, key: key)
    }

    /// The `Sec-WebSocket-Accept` value for a client key.
    static func acceptKey(for key: String) -> String {
        let digest = Insecure.SHA1.hash(data: Data((key + magicGUID).utf8))
        return Data(digest).base64EncodedString()
    }

    /// Only a browser extension may drive the bridge. A web page's Origin is `http://` or
    /// `https://`; an extension's is `chrome-extension://<id>` (Brave ships the same scheme).
    static func isAllowed(origin: String?) -> Bool {
        guard let origin = origin?.lowercased() else { return false }
        return origin.hasPrefix("chrome-extension://") || origin.hasPrefix("brave-extension://")
    }

    /// The 101 response for an allowed upgrade, or nil when the Origin is refused.
    static func response(for request: Request) -> String? {
        guard request.method == "GET", isAllowed(origin: request.headers["origin"]) else { return nil }
        return [
            "HTTP/1.1 101 Switching Protocols",
            "Upgrade: websocket",
            "Connection: Upgrade",
            "Sec-WebSocket-Accept: \(acceptKey(for: request.key))",
            "",
            ""
        ].joined(separator: "\r\n")
    }
}

/// Minimal WebSocket frame codec (RFC 6455) for small JSON text messages.
enum WebSocketFrame {
    struct Message: Equatable, Sendable {
        let opcode: UInt8
        let payload: Data
    }

    enum Opcode: UInt8 {
        case continuation = 0x0
        case text = 0x1
        case binary = 0x2
        case close = 0x8
        case ping = 0x9
        case pong = 0xA
    }

    /// Decodes one complete frame from the front of `data`, returning the message and how many
    /// bytes it consumed — or nil if more bytes are needed.
    static func decode(_ data: Data) -> (message: Message, consumed: Int)? {
        let bytes = Array(data)  // index from 0 regardless of the slice's origin
        guard bytes.count >= 2 else { return nil }
        let opcode = bytes[0] & 0x0F
        let masked = (bytes[1] & 0x80) != 0
        var length = Int(bytes[1] & 0x7F)
        var offset = 2
        if length == 126 {
            guard bytes.count >= 4 else { return nil }
            length = Int(bytes[2]) << 8 | Int(bytes[3])
            offset = 4
        } else if length == 127 {
            guard bytes.count >= 10 else { return nil }
            length = 0
            for i in 0..<8 { length = length << 8 | Int(bytes[2 + i]) }
            offset = 10
        }
        var maskKey: [UInt8] = []
        if masked {
            guard bytes.count >= offset + 4 else { return nil }
            maskKey = Array(bytes[offset..<offset + 4])
            offset += 4
        }
        guard bytes.count >= offset + length else { return nil }
        var payload = Array(bytes[offset..<offset + length])
        if masked {
            for i in 0..<payload.count { payload[i] ^= maskKey[i % 4] }
        }
        return (Message(opcode: opcode, payload: Data(payload)), offset + length)
    }

    /// Builds a server→client frame (never masked, per RFC 6455).
    static func encode(_ payload: Data, opcode: Opcode) -> Data {
        var out = Data()
        out.append(0x80 | opcode.rawValue)
        if payload.count < 126 {
            out.append(UInt8(payload.count))
        } else if payload.count <= 0xFFFF {
            out.append(126)
            out.append(UInt8((payload.count >> 8) & 0xFF))
            out.append(UInt8(payload.count & 0xFF))
        } else {
            out.append(127)
            for shift in stride(from: 56, through: 0, by: -8) {
                out.append(UInt8((payload.count >> shift) & 0xFF))
            }
        }
        out.append(payload)
        return out
    }
}
