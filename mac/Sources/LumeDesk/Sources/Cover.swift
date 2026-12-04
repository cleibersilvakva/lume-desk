import CoreGraphics
import CryptoKit
import Foundation
import ImageIO

public enum CoverSource: Equatable {
    case none
    case url(id: String, url: String)
    case data(id: String, imageData: Data)

    public var id: String {
        switch self {
        case .none: return ""
        case .url(let id, _): return id
        case .data(let id, _): return id
        }
    }

    public static func fromURL(_ rawURL: String) -> CoverSource {
        let normalized = CoverProcessor.normalizeURL(rawURL)
        let id = CoverProcessor.coverID(for: normalized)
        guard !id.isEmpty, !normalized.isEmpty else { return .none }
        return .url(id: id, url: normalized)
    }

    public static func fromImageData(_ data: Data) -> CoverSource {
        guard !data.isEmpty else { return .none }
        let id = CoverProcessor.coverID(forData: data)
        return .data(id: id, imageData: data)
    }
}

public enum CoverProcessor {
    public static let size = 240
    public static let chunkBytes = 600
    public static let totalBytes = size * size * 2 // 115,200 bytes

    /// Normalizes Spotify artwork URLs (`open.spotify.com/image/...` -> `i.scdn.co/image/...`).
    /// Returns empty string for non-HTTP URLs (e.g. local files).
    public static func normalizeURL(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let openPrefix = "https://open.spotify.com/image/"
        if trimmed.hasPrefix(openPrefix) {
            if let lastSlash = trimmed.lastIndex(of: "/") {
                let tail = trimmed[trimmed.index(after: lastSlash)...]
                return "https://i.scdn.co/image/\(tail)"
            }
        }
        guard trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") else {
            return ""
        }
        return trimmed
    }

    /// First 10 lowercase hex characters of SHA-1 of the normalized URL's UTF-8 bytes, or empty if invalid.
    public static func coverID(for rawURL: String) -> String {
        let url = normalizeURL(rawURL)
        guard !url.isEmpty else { return "" }
        return coverID(forData: Data(url.utf8))
    }

    /// First 10 lowercase hex characters of SHA-1 of arbitrary bytes.
    public static func coverID(forData data: Data) -> String {
        guard !data.isEmpty else { return "" }
        let digest = Insecure.SHA1.hash(data: data)
        var hex = ""
        hex.reserveCapacity(10)
        for byte in digest.prefix(5) {
            hex += String(format: "%02x", byte)
        }
        return hex
    }

    /// Encodes an 8-bit RGB pixel to RGB565 little-endian bytes `[lo, hi]`.
    public static func rgb565LE(r: UInt8, g: UInt8, b: UInt8) -> (UInt8, UInt8) {
        let v: UInt16 = (UInt16(r & 0xF8) << 8)
            | (UInt16(g & 0xFC) << 3)
            | (UInt16(b) >> 3)
        return (UInt8(v & 0xFF), UInt8(v >> 8))
    }

    /// Decodes an encoded image (JPEG/PNG/TIFF/etc.), center-crops & scales to cover 240×240,
    /// and converts row-by-row (top to bottom) to 115,200 bytes of RGB565 little-endian.
    public static func convertToRGB565(imageData: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(imageData as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }
        return convertToRGB565(cgImage: cgImage)
    }

    public static func convertToRGB565(cgImage: CGImage) -> Data? {
        let srcW = cgImage.width
        let srcH = cgImage.height
        guard srcW > 0, srcH > 0 else { return nil }

        // Center-crop to square before scaling to 240×240 (equivalent to PIL ImageOps.fit).
        let side = min(srcW, srcH)
        let cropRect = CGRect(
            x: (srcW - side) / 2,
            y: (srcH - side) / 2,
            width: side,
            height: side
        )
        let cropped = cgImage.cropping(to: cropRect) ?? cgImage

        let dstSize = Self.size
        let bytesPerRow = dstSize * 4
        var rgba = [UInt8](repeating: 0, count: dstSize * bytesPerRow)

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(
            rawValue: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        )

        let rendered: Bool = rgba.withUnsafeMutableBytes { ptr in
            guard let base = ptr.baseAddress,
                  let ctx = CGContext(
                      data: base,
                      width: dstSize,
                      height: dstSize,
                      bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow,
                      space: colorSpace,
                      bitmapInfo: bitmapInfo.rawValue
                  ) else {
                return false
            }
            ctx.interpolationQuality = .high
            ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: dstSize, height: dstSize))
            ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: dstSize, height: dstSize))
            return true
        }
        guard rendered else { return nil }

        var out = Data(count: Self.totalBytes)
        out.withUnsafeMutableBytes { dstRaw in
            let dst = dstRaw.bindMemory(to: UInt8.self)
            var outIdx = 0
            for px in 0..<(dstSize * dstSize) {
                let inIdx = px * 4
                let (lo, hi) = rgb565LE(r: rgba[inIdx], g: rgba[inIdx + 1], b: rgba[inIdx + 2])
                dst[outIdx] = lo
                dst[outIdx + 1] = hi
                outIdx += 2
            }
        }
        return out
    }
}

/// Manages cover caching and chunked transmission in response to `R\tid\toffset`.
/// Supports both HTTP URLs (Spotify, YouTube, iTunes) and raw image bytes (Apple Music).
/// State is owned by `linkQueue`; download and pacing loop run on a background utility queue.
public final class CoverSender {
    private let linkQueue: DispatchQueue
    private let workQueue = DispatchQueue(label: "com.lumedesk.mac.cover", qos: .userInitiated, attributes: .concurrent)
    private let session: URLSession

    private var currentSource: CoverSource = .none
    private var cachedPixelsID: String = ""
    private var cachedPixels: Data?
    private var generation: UInt64 = 0

    /// Must be called on `linkQueue`. Sends a protocol line (A chunk).
    public var sendLine: ((String) -> Void)?
    /// Must be called on `linkQueue`. Returns true if USB serial is currently active.
    public var isUSBConnected: (() -> Bool)?
    /// Must be called on `linkQueue`. Returns current BLE bulk queue length.
    public var bleBulkCount: (() -> Int)?
    /// Must be called on `linkQueue`. Clears stale BLE bulk chunks before resuming an offset.
    public var clearBLEBulk: (() -> Void)?

    public init(linkQueue: DispatchQueue) {
        self.linkQueue = linkQueue
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 15
        self.session = URLSession(configuration: cfg)
    }

    /// Updates the current track's cover metadata. Must be called on `linkQueue`.
    public func updateCurrentTrack(source: CoverSource) {
        guard source != currentSource else { return }
        currentSource = source
        if source.id != cachedPixelsID {
            cachedPixelsID = ""
            cachedPixels = nil
        }
        generation &+= 1
    }

    /// Compatibility helper for URL-only callers. Must be called on `linkQueue`.
    public func updateCurrentTrack(artID: String, artURL: String) {
        if artID.isEmpty || artURL.isEmpty {
            updateCurrentTrack(source: .none)
        } else {
            updateCurrentTrack(source: .url(id: artID, url: artURL))
        }
    }

    /// Handles `R\tid\toffset` from the gadget. Must be called on `linkQueue`.
    public func handleRequest(id: String, offset: Int) {
        guard !id.isEmpty, id == currentSource.id else {
            Log.shared.info("gadget pediu a capa \(id) (não é a faixa atual)", category: "spotify")
            return
        }

        generation &+= 1
        let expectedGen = generation
        let sourceSnapshot = currentSource
        let existingPixels = (cachedPixelsID == id) ? cachedPixels : nil

        // Flush any stale queued bulk chunks for an earlier offset on BLE.
        clearBLEBulk?()

        if offset > 0 {
            Log.shared.info("gadget pediu o resto da capa \(id) a partir de \(offset)", category: "spotify")
        }

        workQueue.async { [weak self] in
            self?.runTransfer(
                id: id,
                source: sourceSnapshot,
                offset: offset,
                expectedGen: expectedGen,
                existingPixels: existingPixels
            )
        }
    }

    private func runTransfer(
        id: String,
        source: CoverSource,
        offset: Int,
        expectedGen: UInt64,
        existingPixels: Data?
    ) {
        let pixels: Data
        if let existingPixels {
            pixels = existingPixels
        } else {
            let rawImageData: Data
            switch source {
            case .none:
                return
            case .data(_, let bytes):
                rawImageData = bytes
            case .url(_, let urlString):
                guard let url = URL(string: urlString) else {
                    Log.shared.warning("capa: falhou: URL inválida", category: "spotify")
                    return
                }
                guard let downloaded = fetchImageSync(from: url) else {
                    return
                }
                rawImageData = downloaded
            }

            guard let converted = CoverProcessor.convertToRGB565(imageData: rawImageData) else {
                Log.shared.warning("capa: falhou: não foi possível decodificar imagem", category: "spotify")
                return
            }
            let stillValid: Bool = linkQueue.sync {
                guard self.currentSource.id == id && self.generation == expectedGen else {
                    return false
                }
                self.cachedPixelsID = id
                self.cachedPixels = converted
                return true
            }
            guard stillValid else { return }
            Log.shared.info("capa: \(id) \(converted.count) bytes", category: "spotify")
            pixels = converted
        }

        let alignedStart = max(0, offset - (offset % CoverProcessor.chunkBytes))
        let startTime = Date()

        var off = alignedStart
        while off < pixels.count {
            let end = min(pixels.count, off + CoverProcessor.chunkBytes)
            let slice = pixels[off..<end]
            let line = Messages.artChunk(id: id, offset: off, base64: slice.base64EncodedString())

            let stepResult: (valid: Bool, viaUSB: Bool) = linkQueue.sync {
                guard self.currentSource.id == id && self.generation == expectedGen else {
                    return (false, false)
                }
                self.sendLine?(line)
                return (true, self.isUSBConnected?() ?? false)
            }
            guard stepResult.valid else { return }

            if stepResult.viaUSB {
                usleep(100_000) // 100 ms (~8 KB/s, below 11.5 KB/s of 115200 baud)
            } else {
                usleep(20_000) // let line settle into BLE bulk queue
                while true {
                    let shouldWait: Bool = linkQueue.sync {
                        guard self.currentSource.id == id && self.generation == expectedGen else {
                            return false
                        }
                        if self.isUSBConnected?() == true {
                            return false
                        }
                        return (self.bleBulkCount?() ?? 0) >= 4
                    }
                    if !shouldWait { break }
                    usleep(50_000)
                }
            }
            off += CoverProcessor.chunkBytes
        }

        let finishedVia: String? = linkQueue.sync {
            guard self.currentSource.id == id && self.generation == expectedGen else {
                return nil
            }
            return (self.isUSBConnected?() == true) ? "USB" : "Bluetooth"
        }
        if let via = finishedVia {
            let elapsed = Int(Date().timeIntervalSince(startTime).rounded())
            Log.shared.info("capa enviada: \(id) por \(via) em \(elapsed) s", category: "spotify")
        }
    }

    private func fetchImageSync(from url: URL) -> Data? {
        let sem = DispatchSemaphore(value: 0)
        var resultData: Data?
        var resultError: Error?

        let task = session.dataTask(with: url) { data, response, error in
            if let error {
                resultError = error
            } else if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                resultError = NSError(domain: "CoverSender", code: http.statusCode, userInfo: [
                    NSLocalizedDescriptionKey: "HTTP \(http.statusCode)"
                ])
            } else {
                resultData = data
            }
            sem.signal()
        }
        task.resume()
        if sem.wait(timeout: .now() + 16) == .timedOut {
            task.cancel()
            Log.shared.warning("capa: falhou: timeout baixando imagem", category: "spotify")
            return nil
        }
        if let resultError {
            Log.shared.warning("capa: falhou: \(resultError.localizedDescription)", category: "spotify")
            return nil
        }
        return resultData
    }
}
