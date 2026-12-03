import Foundation

public enum LineCodec {
    /// CRC-8 (polynomial 0x07, initial value 0x00, no reflection, no final XOR).
    public static func crc8<S: Sequence>(_ data: S) -> UInt8 where S.Element == UInt8 {
        var c: UInt8 = 0
        for b in data {
            c ^= b
            for _ in 0..<8 {
                c = (c & 0x80) != 0 ? (c << 1) ^ 0x07 : (c << 1)
            }
        }
        return c
    }

    /// Encodes a protocol line body into UTF-8 bytes terminated by `\t~xx\n`.
    public static func encode(_ line: String) -> Data {
        let body = Data(line.utf8)
        let checksum = crc8(body)
        let suffix = String(format: "\t~%02x\n", checksum)
        var out = Data(capacity: body.count + 5)
        out.append(body)
        out.append(contentsOf: suffix.utf8)
        return out
    }

    /// Validates the trailing `\t~xx` CRC-8 checksum and returns the body without suffix, or nil if invalid.
    public static func decode(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let sepRange = trimmed.range(of: "\t~", options: .backwards) else {
            return nil
        }
        let body = String(trimmed[..<sepRange.lowerBound])
        let tail = String(trimmed[sepRange.upperBound...])
        guard tail.utf8.count == 2 else {
            return nil
        }
        for scalar in tail.unicodeScalars {
            let v = scalar.value
            let isHex = (v >= 0x30 && v <= 0x39)
                || (v >= 0x61 && v <= 0x66)
                || (v >= 0x41 && v <= 0x46)
            if !isHex { return nil }
        }
        guard let expected = UInt8(tail, radix: 16) else {
            return nil
        }
        return crc8(body.utf8) == expected ? body : nil
    }
}

/// Splits incoming raw byte streams into trimmed UTF-8 lines delimited by `\n`,
/// keeping at most 1024 bytes of any unterminated line to bound memory on noisy logs.
public struct LineSplitter {
    public static let maxBufferedBytes = 1024

    private var buffer = Data()

    public init() {}

    public mutating func reset() {
        buffer.removeAll(keepingCapacity: false)
    }

    /// Appends raw bytes and returns all complete lines decoded as UTF-8 (with replacement for invalid sequences),
    /// with leading/trailing whitespace and `\r` stripped.
    public mutating func feed(_ data: Data) -> [String] {
        guard !data.isEmpty else { return [] }
        buffer.append(data)

        var lines: [String] = []
        var searchStart = buffer.startIndex
        while let nlIndex = buffer[searchStart...].firstIndex(of: 0x0A) {
            let slice = buffer[searchStart..<nlIndex]
            let decoded = String(decoding: slice, as: UTF8.self)
            let trimmed = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
            lines.append(trimmed)
            searchStart = buffer.index(after: nlIndex)
        }

        if searchStart > buffer.startIndex {
            buffer.removeSubrange(buffer.startIndex..<searchStart)
        }
        if buffer.count > Self.maxBufferedBytes {
            buffer = Data(buffer.suffix(Self.maxBufferedBytes))
        }
        return lines
    }
}
