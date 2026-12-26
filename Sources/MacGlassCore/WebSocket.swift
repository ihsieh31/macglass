import CryptoKit
import Foundation

public enum WebSocketOpcode: UInt8 {
    case continuation = 0, text = 1, binary = 2, close = 8, ping = 9, pong = 10
}

public enum WebSocketMessage: Equatable {
    case text(String), binary(Data), ping(Data), pong(Data), close
}

public enum WebSocketWire {
    public static func acceptValue(for key: String) -> String {
        let digest = Insecure.SHA1.hash(data: Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8))
        return Data(digest).base64EncodedString()
    }

    /// Server frames are never masked, so only a header has to be put in front of the payload.
    public static func header(_ opcode: WebSocketOpcode, length: Int) -> Data {
        var h = Data([0x80 | opcode.rawValue])
        if length < 126 {
            h.append(UInt8(length))
        } else if length <= 0xFFFF {
            h.append(126)
            h.append(contentsOf: [UInt8(length >> 8), UInt8(length & 0xFF)])
        } else {
            h.append(127)
            h.append(contentsOf: (0..<8).reversed().map { UInt8((UInt64(length) >> (UInt64($0) * 8)) & 0xFF) })
        }
        return h
    }
}

public final class WebSocketParser {
    public enum ParseError: Error { case unmasked, tooLarge, badOpcode, badText }

    private var buffer = [UInt8]()
    private var fragments = [UInt8]()
    private var fragmentOpcode: WebSocketOpcode?
    private let maxMessage: Int

    public init(maxMessage: Int = 8 * 1024 * 1024) { self.maxMessage = maxMessage }

    public func append(_ data: Data) { buffer.append(contentsOf: data) }

    public func next() throws -> WebSocketMessage? {
        while true {
            guard buffer.count >= 2 else { return nil }
            let fin = buffer[0] & 0x80 != 0
            guard let opcode = WebSocketOpcode(rawValue: buffer[0] & 0x0F) else { throw ParseError.badOpcode }
            guard buffer[1] & 0x80 != 0 else { throw ParseError.unmasked }
            var length = Int(buffer[1] & 0x7F)
            var offset = 2
            if length == 126 {
                guard buffer.count >= 4 else { return nil }
                length = Int(buffer[2]) << 8 | Int(buffer[3]); offset = 4
            } else if length == 127 {
                guard buffer.count >= 10 else { return nil }
                let wide = buffer[2..<10].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
                guard wide <= UInt64(maxMessage) else { throw ParseError.tooLarge }
                length = Int(wide); offset = 10
            }
            guard length + fragments.count <= maxMessage else { throw ParseError.tooLarge }
            guard buffer.count >= offset + 4 + length else { return nil }
            let mask = Array(buffer[offset..<offset + 4])
            var payload = Array(buffer[(offset + 4)..<(offset + 4 + length)])
            for i in payload.indices { payload[i] ^= mask[i & 3] }
            buffer.removeFirst(offset + 4 + length)

            switch opcode {
            case .close: return .close
            case .ping: return .ping(Data(payload))
            case .pong: return .pong(Data(payload))
            case .continuation:
                guard let started = fragmentOpcode else { throw ParseError.badOpcode }
                fragments += payload
                guard fin else { continue }
                let whole = fragments
                fragments = []; fragmentOpcode = nil
                return try message(started, whole)
            case .text, .binary:
                if fin { return try message(opcode, payload) }
                fragmentOpcode = opcode
                fragments = payload
            }
        }
    }

    private func message(_ opcode: WebSocketOpcode, _ bytes: [UInt8]) throws -> WebSocketMessage {
        guard opcode == .text else { return .binary(Data(bytes)) }
        guard let s = String(bytes: bytes, encoding: .utf8) else { throw ParseError.badText }
        return .text(s)
    }
}
