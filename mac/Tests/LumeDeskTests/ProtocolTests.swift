import XCTest
@testable import LumeDesk

final class ProtocolTests: XCTestCase {

    // MARK: - CRC-8 vectors (Section 13)

    func testCRC8Vectors() {
        let vectors: [(String, UInt8)] = [
            ("S\t12\t48\t63", 0xd7),
            ("C\ttoggle", 0xe6),
            ("R\t0a1b2c3d4e\t1200", 0x7c),
            ("T\t09:05\tqua, 2 dez\tTer 1|Qua 2|Qui 3", 0x9a),
            ("N\t19:20\tMensagens\tAna\tChego às 8 — ok?", 0xdb),
            ("", 0x00)
        ]

        for (body, expected) in vectors {
            let actual = LineCodec.crc8(body.utf8)
            XCTAssertEqual(
                actual,
                expected,
                "CRC mismatch for \(body.debugDescription): got \(String(format: "%02x", actual)), expected \(String(format: "%02x", expected))"
            )
        }
    }

    // MARK: - Encode / Decode (Section 13)

    func testEncodeAndDecode() {
        XCTAssertEqual(LineCodec.encode("C\ttoggle"), Data("C\ttoggle\t~e6\n".utf8))
        XCTAssertEqual(LineCodec.decode("C\ttoggle\t~e6"), "C\ttoggle")
        XCTAssertEqual(LineCodec.decode("  C\ttoggle\t~e6\r\n"), "C\ttoggle")
        XCTAssertNil(LineCodec.decode("C\ttoggle\t~e7"))
        XCTAssertNil(LineCodec.decode("C\ttoggle"))
        XCTAssertNil(LineCodec.decode("C\ttoggle\t~e"))
        XCTAssertNil(LineCodec.decode("C\ttoggle\t~e60"))
        XCTAssertNil(LineCodec.decode("C\ttoggle\t~zz"))
    }

    func testDecodeUsesLastSeparator() {
        let body = "N\t10:00\tApp\tTest\tliteral \t~00 inside"
        let encoded = String(decoding: LineCodec.encode(body), as: UTF8.self)
        XCTAssertEqual(LineCodec.decode(encoded), body)
    }

    // MARK: - Clean (Section 13)

    func testCleanHTMLAndWhitespace() {
        XCTAssertEqual(clean("<b>Oi</b>\tmundo\n&amp; tal", limit: 100), "Oi mundo & tal")
        XCTAssertEqual(clean("  <a href=\"x\">Olá</a>\r\n\t&lt;teste&gt; &quot;ok&quot; &#39;1&#39; &#65; &#x42;  ", limit: 100),
                       "Olá <teste> \"ok\" '1' A B")
        XCTAssertEqual(clean("a&nbsp;b", limit: 100), "a\u{00A0}b")
        XCTAssertEqual(clean("&nbsp;ola&nbsp;", limit: 100), "ola")
    }

    func testCleanTruncationByUnicodeScalars() {
        let fiftyA = String(repeating: "a", count: 50)
        XCTAssertEqual(clean(fiftyA, limit: 40), String(repeating: "a", count: 39) + "…")

        let accented = "áéíóú"
        XCTAssertEqual(clean(accented, limit: 5), "áéíóú")
        XCTAssertEqual(clean(accented, limit: 4), "áéí…")
    }

    // MARK: - LineSplitter (Section 13)

    func testLineSplitterMultiByteUTF8SplitAcrossChunks() {
        var splitter = LineSplitter()
        let full = Data("N\t19:20\tMensagens\tAna\tChego às 8 — ok?\t~db\n".utf8)
        // Cut right inside the multi-byte em-dash ("—" is 3 UTF-8 bytes: E2 80 94) and inside "à" (C3 A0)
        let cut1 = full.prefix(30)
        let cut2 = full.dropFirst(30).prefix(8)
        let cut3 = full.dropFirst(38)

        XCTAssertEqual(splitter.feed(Data(cut1)), [])
        XCTAssertEqual(splitter.feed(Data(cut2)), [])
        let lines = splitter.feed(Data(cut3))
        XCTAssertEqual(lines, ["N\t19:20\tMensagens\tAna\tChego às 8 — ok?\t~db"])
        XCTAssertEqual(LineCodec.decode(lines[0]), "N\t19:20\tMensagens\tAna\tChego às 8 — ok?")
    }

    func testLineSplitterCapsUnterminatedBufferTo1024Bytes() {
        var splitter = LineSplitter()
        let noise = Data(repeating: UInt8(ascii: "x"), count: 2048)
        XCTAssertEqual(splitter.feed(noise), [])
        let tail = Data("END\n".utf8)
        let lines = splitter.feed(tail)
        XCTAssertEqual(lines.count, 1)
        XCTAssertEqual(lines[0].utf8.count, 1024 + 3)
        XCTAssertTrue(lines[0].hasSuffix("END"))
    }

    // MARK: - Messages

    func testMessageConstructors() {
        XCTAssertEqual(Messages.stats(cpu: 12, ram: 48, disk: 63), "S\t12\t48\t63")
        XCTAssertEqual(Messages.stats(cpu: -5, ram: 150, disk: 0), "S\t0\t100\t0")

        XCTAssertEqual(Messages.stoppedMusic, "M\tstopped\t\t\t\t")
        XCTAssertEqual(
            Messages.music(state: .playing, title: "Song\t1", artist: "Artist", album: "Album", artId: "0a1b2c3d4e"),
            "M\tplaying\tSong 1\tARTIST\tAlbum\t0a1b2c3d4e"
        )
        // Invalid art ID must be dropped to empty so firmware does not reject the M line
        XCTAssertEqual(
            Messages.music(state: .playing, title: "Song", artist: "Artist", album: "Album", artId: "INVALID"),
            "M\tplaying\tSong\tARTIST\tAlbum\t"
        )

        XCTAssertEqual(Messages.page(0), "P\t0")
        XCTAssertEqual(Messages.page(2), "P\t2")
        XCTAssertEqual(Messages.page(3), "P\t0")
        XCTAssertEqual(Messages.snapshot(), "X")
    }

    func testParseIncoming() {
        XCTAssertEqual(Messages.parseIncoming("C\ttoggle\t~e6"), .mediaCommand(.toggle))
        XCTAssertEqual(Messages.parseIncoming("R\t0a1b2c3d4e\t1200\t~7c"), .artRequest(id: "0a1b2c3d4e", offset: 1200))
        XCTAssertEqual(Messages.parseIncoming("C\ttoggle\t~00"), .corruptedControl(raw: "C\ttoggle\t~00"))
        XCTAssertEqual(Messages.parseIncoming("R\t0a1b2c3d4e\t0"), .corruptedControl(raw: "R\t0a1b2c3d4e\t0"))
        XCTAssertEqual(Messages.parseIncoming("E (link) descartada (crc): foo"), .deviceLog("E (link) descartada (crc): foo"))
        XCTAssertEqual(Messages.parseIncoming("W (123) ble: connected"), .deviceLog("W (123) ble: connected"))
        XCTAssertEqual(Messages.parseIncoming("Guru Meditation Error: Core 0"), .deviceLog("Guru Meditation Error: Core 0"))
        XCTAssertEqual(Messages.parseIncoming("I (100) boot: normal log"), .ignored)
    }
}
