import XCTest
@testable import MacGlassCore

final class CodecStringTests: XCTestCase {
    func testStrings() {
        XCTAssertEqual(CodecString.h264(avcC: Data([1, 0x64, 0x00, 0x33])), "avc1.640033")
        // Main profile, level 5.1, progressive + frame-only constraint flags.
        XCTAssertEqual(CodecString.hevc(hvcC: Data([1, 0x01, 0x60, 0, 0, 0, 0xB0, 0, 0, 0, 0, 0, 153])), "hvc1.1.6.L153.B0")
        XCTAssertNil(CodecString.hevc(hvcC: Data([1])))
    }
}
