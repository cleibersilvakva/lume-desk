import CoreGraphics
import Foundation
import Testing
@testable import LumeDesk

@Suite("Cover Tests")
struct CoverTests {

    @Test("Cover ID matches spec SHA-1 vector and normalizes Spotify URLs")
    func coverIDAndURLNormalization() {
        let cdnURL = "https://i.scdn.co/image/ab67616d0000b273e8b066f70c206551210d902b"
        let openURL = "https://open.spotify.com/image/ab67616d0000b273e8b066f70c206551210d902b"

        #expect(CoverProcessor.coverID(for: cdnURL) == "2d30c1710c")
        #expect(CoverProcessor.normalizeURL(openURL) == cdnURL)
        #expect(CoverProcessor.coverID(for: openURL) == "2d30c1710c")
        #expect(CoverProcessor.normalizeURL("spotify:local:foo") == "")
        #expect(CoverProcessor.coverID(for: "spotify:local:foo") == "")
        #expect(CoverProcessor.coverID(for: "") == "")
    }

    @Test("RGB565 little-endian matches all spec vectors")
    func rgb565Vectors() {
        let vectors: [(UInt8, UInt8, UInt8, UInt8, UInt8)] = [
            (255, 0, 0, 0x00, 0xf8),
            (0, 255, 0, 0xe0, 0x07),
            (0, 0, 255, 0x1f, 0x00),
            (255, 255, 255, 0xff, 0xff),
            (18, 52, 86, 0xaa, 0x11)
        ]

        for (r, g, b, expLo, expHi) in vectors {
            let (lo, hi) = CoverProcessor.rgb565LE(r: r, g: g, b: b)
            #expect(lo == expLo && hi == expHi, "RGB(\(r),\(g),\(b)) mismatch")
        }
    }

    @Test("Center-crop and top-to-bottom RGB565 conversion produces 115200 bytes in right orientation")
    func convertToRGB565CenterCropAndOrientation() {
        // Build a 400×200 RGBA image:
        // - Left 100px and right 100px: green (should be cropped off by 200×200 center crop)
        // - Center 200px, top half (y 0..99): pure red (255, 0, 0) -> 0x00 0xf8
        // - Center 200px, bottom half (y 100..199): pure blue (0, 0, 255) -> 0x1f 0x00
        let w = 400
        let h = 200
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let idx = (y * w + x) * 4
                if x < 100 || x >= 300 {
                    pixels[idx] = 0; pixels[idx + 1] = 255; pixels[idx + 2] = 0; pixels[idx + 3] = 255
                } else if y < 100 {
                    pixels[idx] = 255; pixels[idx + 1] = 0; pixels[idx + 2] = 0; pixels[idx + 3] = 255
                } else {
                    pixels[idx] = 0; pixels[idx + 1] = 0; pixels[idx + 2] = 255; pixels[idx + 3] = 255
                }
            }
        }

        let cs = CGColorSpaceCreateDeviceRGB()
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
        let provider = CGDataProvider(data: Data(pixels) as CFData)!
        let cgImage = CGImage(
            width: w,
            height: h,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: w * 4,
            space: cs,
            bitmapInfo: info,
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )!

        let rgb565 = CoverProcessor.convertToRGB565(cgImage: cgImage)
        #expect(rgb565 != nil)
        guard let data = rgb565 else { return }
        #expect(data.count == 115_200)

        // Check pixel at row 10, col 10 (top-left of cropped area -> red)
        let topIdx = (10 * 240 + 10) * 2
        #expect(data[topIdx] == 0x00 && data[topIdx + 1] == 0xf8)

        // Check pixel at row 230, col 230 (bottom-right of cropped area -> blue)
        let botIdx = (230 * 240 + 230) * 2
        #expect(data[botIdx] == 0x1f && data[botIdx + 1] == 0x00)
    }
}
