import Foundation

/// Builds the codec names WebCodecs expects from the encoder's own configuration record.
public enum CodecString {
    public static func h264(avcC: Data) -> String? {
        let b = [UInt8](avcC)
        guard b.count >= 4 else { return nil }
        return String(format: "avc1.%02X%02X%02X", b[1], b[2], b[3])
    }

    public static func hevc(hvcC: Data) -> String? {
        let b = [UInt8](hvcC)
        guard b.count >= 13 else { return nil }
        let space = ["", "A", "B", "C"][Int(b[1] >> 6)]
        let tier = b[1] & 0x20 != 0 ? "H" : "L"
        let compatibility = b[2..<6].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        let reversed = (0..<32).reduce(UInt32(0)) { $0 | ((compatibility >> UInt32($1)) & 1) << UInt32(31 - $1) }
        var constraints = Array(b[6..<12])
        while constraints.last == 0 { constraints.removeLast() }
        var s = "hvc1.\(space)\(b[1] & 0x1F).\(String(reversed, radix: 16, uppercase: true)).\(tier)\(b[12])"
        for c in constraints { s += "." + String(c, radix: 16, uppercase: true) }
        return s
    }
}
