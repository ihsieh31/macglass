import XCTest
@testable import MacGlassCore

final class WireTests: XCTestCase {
    func testParsesRequestAndReportsConsumedBytes() throws {
        let raw = Data("GET /ws/video?s=ab%20c&x HTTP/1.1\r\nHost: mac\r\nUpgrade: WebSocket\r\nSec-WebSocket-Key: k\r\n\r\nREST".utf8)
        let (r, n) = try XCTUnwrap(HTTPRequest.parse(raw))
        XCTAssertEqual(r.path, "/ws/video")
        XCTAssertEqual(r.query, ["s": "ab c", "x": ""])
        XCTAssertTrue(r.isWebSocketUpgrade)
        XCTAssertEqual(raw.dropFirst(n), Data("REST".utf8))
    }

    func testIncompleteAndOversizedHeaders() throws {
        XCTAssertNil(try HTTPRequest.parse(Data("GET / HTTP/1.1\r\nHost: m".utf8)))
        XCTAssertThrowsError(try HTTPRequest.parse(Data(repeating: 65, count: HTTPRequest.maxHeaderBytes + 1)))
        XCTAssertThrowsError(try HTTPRequest.parse(Data("nonsense\r\n\r\n".utf8)))
    }

    func testStaticPathsCannotEscapeRoot() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("mg-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("x".utf8).write(to: root.appendingPathComponent("index.html"))
        XCTAssertEqual(HTTPResponse.resolve(path: "/", root: root)?.lastPathComponent, "index.html")
        XCTAssertNil(HTTPResponse.resolve(path: "/../etc/passwd", root: root))
        XCTAssertNil(HTTPResponse.resolve(path: "//../../etc/passwd", root: root))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("leak"), withDestinationURL: URL(fileURLWithPath: "/etc/hosts"))
        XCTAssertNil(HTTPResponse.resolve(path: "/leak", root: root))
    }

    func testAcceptKeyMatchesRFC6455Example() {
        XCTAssertEqual(WebSocketWire.acceptValue(for: "dGhlIHNhbXBsZSBub25jZQ=="), "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=")
    }

    func testHeaderLengths() {
        XCTAssertEqual([UInt8](WebSocketWire.header(.binary, length: 5)), [0x82, 5])
        XCTAssertEqual([UInt8](WebSocketWire.header(.binary, length: 300)), [0x82, 126, 1, 44])
        XCTAssertEqual([UInt8](WebSocketWire.header(.text, length: 70000)), [0x81, 127, 0, 0, 0, 0, 0, 1, 0x11, 0x70])
    }

    private func masked(_ opcode: UInt8, _ payload: [UInt8], fin: Bool = true) -> Data {
        let mask: [UInt8] = [1, 2, 3, 4]
        var out: [UInt8] = [(fin ? 0x80 : 0) | opcode]
        if payload.count < 126 { out.append(0x80 | UInt8(payload.count)) }
        else { out += [0x80 | 126, UInt8(payload.count >> 8), UInt8(payload.count & 255)] }
        return Data(out + mask + payload.enumerated().map { $1 ^ mask[$0 & 3] })
    }

    func testParserHandlesSplitDeliveryAndFragments() throws {
        let p = WebSocketParser()
        let bytes = masked(1, Array("你好".utf8)) + masked(2, Array(repeating: 7, count: 500))
        for b in bytes.dropLast(1) { p.append(Data([b])) }
        XCTAssertEqual(try p.next(), .text("你好"))
        XCTAssertNil(try p.next())
        p.append(bytes.suffix(1))
        XCTAssertEqual(try p.next(), .binary(Data(repeating: 7, count: 500)))

        // A ping may arrive between two fragments of one message.
        p.append(masked(1, Array("ab".utf8), fin: false) + masked(9, [1]) + masked(0, Array("cd".utf8)))
        XCTAssertEqual(try p.next(), .ping(Data([1])))
        XCTAssertEqual(try p.next(), .text("abcd"))
    }

    func testParserRejectsUnmaskedAndHugeFrames() {
        let a = WebSocketParser()
        a.append(Data([0x81, 1, 65]))
        XCTAssertThrowsError(try a.next())
        let b = WebSocketParser(maxMessage: 100)
        b.append(Data([0x82, 0xFF, 0x7F, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]))
        XCTAssertThrowsError(try b.next())
    }
}
