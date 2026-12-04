import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import LumeDesk

@Suite("Snapshot Receiver Tests")
struct SnapshotReceiverTests {

    @Test("Extracts SNAP header mid-chunk while passing prior and trailing log lines through")
    func headerMidChunkAndPassthroughLogs() {
        let receiver = SnapshotReceiver()
        var captured: SnapshotResult?
        receiver.onComplete = { captured = $0 }

        #expect(receiver.begin())

        // Build 2x2 RGB565 LE pixels: red, green, blue, white
        let pixels = Data([
            0x00, 0xf8,
            0xe0, 0x07,
            0x1f, 0x00,
            0xff, 0xff
        ])

        // Chunk 1: log line + "\nSNAP 2 2\n" + first 3 bytes of pixels
        var chunk1 = Data("W (10) ui: ok\nSNAP 2 2\n".utf8)
        chunk1.append(pixels.prefix(3))
        let pass1 = receiver.feed(chunk1)
        #expect(String(decoding: pass1, as: UTF8.self) == "W (10) ui: ok\n")
        #expect(captured == nil)
        #expect(receiver.isActive)

        // Chunk 2: remaining 5 bytes of pixels + trailing log line
        var chunk2 = Data(pixels.dropFirst(3))
        chunk2.append(Data("I (11) done\n".utf8))
        let pass2 = receiver.feed(chunk2)
        #expect(String(decoding: pass2, as: UTF8.self) == "I (11) done\n")
        #expect(!receiver.isActive)
        #expect(captured == .image(width: 2, height: 2, rgb565LE: pixels))
    }

    @Test("SNAP 0 0 reports gadget failure cleanly")
    func snapZeroZeroFailsGracefully() {
        let receiver = SnapshotReceiver()
        var captured: SnapshotResult?
        receiver.onComplete = { captured = $0 }

        #expect(receiver.begin())
        let pass = receiver.feed(Data("log\nSNAP 0 0\nafter\n".utf8))
        #expect(String(decoding: pass, as: UTF8.self) == "log\nafter\n")
        #expect(captured == .gadgetFailed)
        #expect(!receiver.isActive)
    }

    @Test("RGB565 LE to PNG produces valid PNG with exact expanded RGB values")
    func rgb565ToPNGConversion() throws {
        let pixels = Data([
            0x00, 0xf8, // red   (255, 0, 0)
            0xe0, 0x07, // green (0, 255, 0)
            0x1f, 0x00, // blue  (0, 0, 255)
            0xff, 0xff  // white (255, 255, 255)
        ])

        let png = SnapshotReceiver.rgb565ToPNG(width: 2, height: 2, rgb565LE: pixels)
        #expect(png != nil)
        guard let pngData = png else { return }

        // Check PNG magic bytes
        #expect(pngData.prefix(8) == Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]))

        let src = CGImageSourceCreateWithData(pngData as CFData, nil)!
        let img = CGImageSourceCreateImageAtIndex(src, 0, nil)!
        #expect(img.width == 2)
        #expect(img.height == 2)

        // Decode back to RGBA8 and verify exact pixels
        var rgba = [UInt8](repeating: 0, count: 2 * 2 * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
        rgba.withUnsafeMutableBytes { ptr in
            let ctx = CGContext(
                data: ptr.baseAddress,
                width: 2,
                height: 2,
                bitsPerComponent: 8,
                bytesPerRow: 2 * 4,
                space: cs,
                bitmapInfo: info.rawValue
            )!
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: 2, height: 2))
        }

        // Pixel (0,0) = Red, (1,0) = Green, (0,1) = Blue, (1,1) = White
        #expect(Array(rgba[0..<3]) == [255, 0, 0])
        #expect(Array(rgba[4..<7]) == [0, 255, 0])
        #expect(Array(rgba[8..<11]) == [0, 0, 255])
        #expect(Array(rgba[12..<15]) == [255, 255, 255])
    }
}
