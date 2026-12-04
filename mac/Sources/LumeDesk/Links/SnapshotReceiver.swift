import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum SnapshotResult: Equatable {
    case image(width: Int, height: Int, rgb565LE: Data)
    case gadgetFailed
    case timeout
}

/// Intercepts raw serial bytes after sending `X`, extracts `\nSNAP w h\n` + raw RGB565 LE pixels,
/// and lets bytes before the header and after the pixel payload pass through to `LineSplitter`.
public final class SnapshotReceiver {
    private static let headerMarker = Data("\nSNAP ".utf8)
    private static let startMarker = Data("SNAP ".utf8)
    private static let headerTimeoutSeconds: TimeInterval = 5.0

    private enum State {
        case idle
        case waitingHeader(deadline: Date, buffer: Data)
        case receivingPixels(width: Int, height: Int, need: Int, buffer: Data)
    }

    private var state: State = .idle
    private var timeoutWorkItem: DispatchWorkItem?

    public var isActive: Bool {
        if case .idle = state { return false }
        return true
    }

    public var onComplete: ((SnapshotResult) -> Void)?

    public init() {}

    /// Starts waiting up to 5 seconds for `\nSNAP w h\n`. Returns false if a capture is already running.
    @discardableResult
    public func begin(on queue: DispatchQueue? = nil, now: Date = Date()) -> Bool {
        guard !isActive else { return false }
        let deadline = now.addingTimeInterval(Self.headerTimeoutSeconds)
        state = .waitingHeader(deadline: deadline, buffer: Data())

        if let queue {
            let item = DispatchWorkItem { [weak self] in
                self?.checkTimeout(now: Date())
            }
            timeoutWorkItem = item
            queue.asyncAfter(deadline: .now() + Self.headerTimeoutSeconds + 0.1, execute: item)
        }
        return true
    }

    public func cancel() {
        timeoutWorkItem?.cancel()
        timeoutWorkItem = nil
        state = .idle
    }

    public func checkTimeout(now: Date = Date()) {
        guard case .waitingHeader(let deadline, _) = state, now > deadline else {
            return
        }
        timeoutWorkItem?.cancel()
        timeoutWorkItem = nil
        state = .idle
        onComplete?(.timeout)
    }

    /// Feeds raw bytes from serial. Returns bytes that should continue to `LineSplitter`.
    public func feed(_ chunk: Data, now: Date = Date()) -> Data {
        switch state {
        case .idle:
            return chunk

        case .waitingHeader(let deadline, var buf):
            buf.append(chunk)

            // Look for "\nSNAP " anywhere, or "SNAP " right at the start of the buffer.
            let headerStart: Data.Index?
            var passthrough = Data()

            if let range = buf.range(of: Self.headerMarker) {
                let afterNL = buf.index(after: range.lowerBound)
                passthrough = Data(buf[..<afterNL])
                headerStart = afterNL
            } else if buf.starts(with: Self.startMarker) {
                headerStart = buf.startIndex
            } else {
                headerStart = nil
            }

            guard let start = headerStart else {
                if now > deadline {
                    timeoutWorkItem?.cancel()
                    timeoutWorkItem = nil
                    state = .idle
                    onComplete?(.timeout)
                    return buf
                }
                // Keep only the last 6 bytes in case "\nSNAP " is split across two chunks; pass earlier bytes through.
                if buf.count > 6 {
                    let keepFrom = buf.index(buf.endIndex, offsetBy: -6)
                    let forward = Data(buf[..<keepFrom])
                    let tail = Data(buf[keepFrom...])
                    state = .waitingHeader(deadline: deadline, buffer: tail)
                    return forward
                }
                state = .waitingHeader(deadline: deadline, buffer: buf)
                return Data()
            }

            let snapBuf = Data(buf[start...])
            return processHeaderAndPixels(snapBuf: snapBuf, passthrough: passthrough)

        case .receivingPixels(let width, let height, let need, var buf):
            buf.append(chunk)
            return finishIfComplete(width: width, height: height, need: need, buf: buf, passthrough: Data())
        }
    }

    private func processHeaderAndPixels(snapBuf: Data, passthrough: Data) -> Data {
        guard let nlIdx = snapBuf.firstIndex(of: 0x0A) else {
            // Header line itself not yet terminated by '\n'; wait for more bytes.
            if case .waitingHeader(let deadline, _) = state {
                state = .waitingHeader(deadline: deadline, buffer: snapBuf)
            }
            return passthrough
        }

        // Parse "SNAP w h"
        let headerLine = String(decoding: snapBuf[..<nlIdx], as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = headerLine.split(whereSeparator: { $0 == " " || $0 == "\t" })
        let afterHeader = Data(snapBuf[snapBuf.index(after: nlIdx)...])

        guard parts.count >= 3,
              parts[0] == "SNAP",
              let w = Int(parts[1]),
              let h = Int(parts[2]),
              w >= 0, h >= 0 else {
            timeoutWorkItem?.cancel()
            timeoutWorkItem = nil
            state = .idle
            onComplete?(.gadgetFailed)
            var out = passthrough
            out.append(snapBuf)
            return out
        }

        timeoutWorkItem?.cancel()
        timeoutWorkItem = nil

        let need = w * h * 2
        if need == 0 {
            state = .idle
            onComplete?(.gadgetFailed)
            var out = passthrough
            out.append(afterHeader)
            return out
        }

        return finishIfComplete(width: w, height: h, need: need, buf: afterHeader, passthrough: passthrough)
    }

    private func finishIfComplete(width: Int, height: Int, need: Int, buf: Data, passthrough: Data) -> Data {
        if buf.count < need {
            state = .receivingPixels(width: width, height: height, need: need, buffer: buf)
            return passthrough
        }

        let raw = Data(buf.prefix(need))
        let rest = Data(buf.dropFirst(need))
        state = .idle
        onComplete?(.image(width: width, height: height, rgb565LE: raw))

        var out = passthrough
        out.append(rest)
        return out
    }

    // MARK: - RGB565 LE -> PNG

    /// Converts raw RGB565 little-endian pixels to PNG data using the spec's 5/6/5 -> 8-bit bit expansion.
    public static func rgb565ToPNG(width: Int, height: Int, rgb565LE: Data) -> Data? {
        guard width > 0, height > 0, rgb565LE.count >= width * height * 2 else {
            return nil
        }

        let pixelCount = width * height
        var rgba = [UInt8](repeating: 255, count: pixelCount * 4)

        rgb565LE.withUnsafeBytes { rawBuf in
            let src = rawBuf.bindMemory(to: UInt8.self)
            for i in 0..<pixelCount {
                let lo = UInt16(src[i * 2])
                let hi = UInt16(src[i * 2 + 1])
                let v = lo | (hi << 8)

                let r = UInt8(((v >> 11) << 3) | (v >> 13))
                let g = UInt8((((v >> 5) & 0x3F) << 2) | ((v >> 9) & 3))
                let b = UInt8(((v & 0x1F) << 3) | ((v >> 2) & 7))

                let outIdx = i * 4
                rgba[outIdx] = r
                rgba[outIdx + 1] = g
                rgba[outIdx + 2] = b
                rgba[outIdx + 3] = 255
            }
        }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(
            rawValue: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        )
        let rgbaData = Data(rgba)
        guard let provider = CGDataProvider(data: rgbaData as CFData),
              let cgImage = CGImage(
                  width: width,
                  height: height,
                  bitsPerComponent: 8,
                  bitsPerPixel: 32,
                  bytesPerRow: width * 4,
                  space: colorSpace,
                  bitmapInfo: bitmapInfo,
                  provider: provider,
                  decode: nil,
                  shouldInterpolate: false,
                  intent: .defaultIntent
              ) else {
            return nil
        }

        let pngData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            pngData,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest) else {
            return nil
        }
        return pngData as Data
    }

    /// Saves PNG data into `~/Pictures/Lume Desk/snap-AAAAMMDD-HHMMSS.png` and returns the saved URL.
    public static func savePNG(_ pngData: Data, date: Date = Date()) throws -> URL {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Pictures/Lume Desk", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyyMMdd-HHmmss"
        let filename = "snap-\(df.string(from: date)).png"
        let url = dir.appendingPathComponent(filename, isDirectory: false)
        try pngData.write(to: url, options: .atomic)
        return url
    }
}
