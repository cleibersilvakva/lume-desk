import Foundation
import Testing
@testable import LumeDesk

@Suite("Protocol Tests")
struct ProtocolTests {

    // MARK: - CRC-8 vectors (Section 13)

    @Test("CRC-8 matches all reference vectors from Python host")
    func crc8Vectors() {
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
            #expect(actual == expected, "CRC mismatch for \(body.debugDescription)")
        }
    }

    // MARK: - Encode / Decode (Section 13)

    @Test("Encode and decode validate CRC-8 suffix")
    func encodeAndDecode() {
        #expect(LineCodec.encode("C\ttoggle") == Data("C\ttoggle\t~e6\n".utf8))
        #expect(LineCodec.decode("C\ttoggle\t~e6") == "C\ttoggle")
        #expect(LineCodec.decode("  C\ttoggle\t~e6\r\n") == "C\ttoggle")
        #expect(LineCodec.decode("C\ttoggle\t~e7") == nil)
        #expect(LineCodec.decode("C\ttoggle") == nil)
        #expect(LineCodec.decode("C\ttoggle\t~e") == nil)
        #expect(LineCodec.decode("C\ttoggle\t~e60") == nil)
        #expect(LineCodec.decode("C\ttoggle\t~zz") == nil)
    }

    @Test("Decode splits on the last TAB-tilde separator")
    func decodeUsesLastSeparator() {
        let body = "N\t10:00\tApp\tTest\tliteral \t~00 inside"
        let encoded = String(decoding: LineCodec.encode(body), as: UTF8.self)
        #expect(LineCodec.decode(encoded) == body)
    }

    // MARK: - Clean (Section 13)

    @Test("Clean strips HTML tags, decodes entities, and normalizes whitespace")
    func cleanHTMLAndWhitespace() {
        #expect(clean("<b>Oi</b>\tmundo\n&amp; tal", limit: 100) == "Oi mundo & tal")
        #expect(
            clean("  <a href=\"x\">Olá</a>\r\n\t&lt;teste&gt; &quot;ok&quot; &#39;1&#39; &#65; &#x42;  ", limit: 100)
                == "Olá <teste> \"ok\" '1' A B"
        )
        #expect(clean("a&nbsp;b", limit: 100) == "a\u{00A0}b")
        #expect(clean("&nbsp;ola&nbsp;", limit: 100) == "ola")
    }

    @Test("Clean truncates by Unicode scalar count with ellipsis")
    func cleanTruncationByUnicodeScalars() {
        let fiftyA = String(repeating: "a", count: 50)
        #expect(clean(fiftyA, limit: 40) == String(repeating: "a", count: 39) + "…")

        let accented = "áéíóú"
        #expect(clean(accented, limit: 5) == "áéíóú")
        #expect(clean(accented, limit: 4) == "áéí…")
    }

    // MARK: - LineSplitter (Section 13)

    @Test("LineSplitter handles multi-byte UTF-8 split across chunks")
    func lineSplitterMultiByteUTF8() {
        var splitter = LineSplitter()
        let full = Data("N\t19:20\tMensagens\tAna\tChego às 8 — ok?\t~db\n".utf8)
        let cut1 = full.prefix(30)
        let cut2 = full.dropFirst(30).prefix(8)
        let cut3 = full.dropFirst(38)

        #expect(splitter.feed(Data(cut1)) == [])
        #expect(splitter.feed(Data(cut2)) == [])
        let lines = splitter.feed(Data(cut3))
        #expect(lines == ["N\t19:20\tMensagens\tAna\tChego às 8 — ok?\t~db"])
        #expect(LineCodec.decode(lines[0]) == "N\t19:20\tMensagens\tAna\tChego às 8 — ok?")
    }

    @Test("LineSplitter caps unterminated line buffer to 1024 bytes")
    func lineSplitterCapsUnterminatedBuffer() {
        var splitter = LineSplitter()
        let noise = Data(repeating: UInt8(ascii: "x"), count: 2048)
        #expect(splitter.feed(noise) == [])
        let lines = splitter.feed(Data("END\n".utf8))
        #expect(lines.count == 1)
        #expect(lines[0].utf8.count == 1024 + 3)
        #expect(lines[0].hasSuffix("END"))
    }

    // MARK: - Messages

    @Test("Message constructors match firmware limits")
    func messageConstructors() {
        #expect(Messages.stats(cpu: 12, ram: 48, disk: 63) == "S\t12\t48\t63")
        #expect(Messages.stats(cpu: -5, ram: 150, disk: 0) == "S\t0\t100\t0")

        #expect(Messages.stoppedMusic == "M\tstopped\t\t\t\t")
        #expect(
            Messages.music(state: .playing, title: "Song\t1", artist: "Artist", album: "Album", artId: "0a1b2c3d4e")
                == "M\tplaying\tSong 1\tARTIST\tAlbum\t0a1b2c3d4e"
        )
        #expect(
            Messages.music(state: .playing, title: "Song", artist: "Artist", album: "Album", artId: "INVALID")
                == "M\tplaying\tSong\tARTIST\tAlbum\t"
        )

        #expect(Messages.page(0) == "P\t0")
        #expect(Messages.page(2) == "P\t2")
        #expect(Messages.page(3) == "P\t0")
        #expect(Messages.snapshot() == "X")
    }

    @Test("Incoming message parser handles commands, art requests, corruption, and logs")
    func parseIncoming() {
        #expect(Messages.parseIncoming("C\ttoggle\t~e6") == .mediaCommand(.toggle))
        #expect(Messages.parseIncoming("R\t0a1b2c3d4e\t1200\t~7c") == .artRequest(id: "0a1b2c3d4e", offset: 1200))
        #expect(Messages.parseIncoming("C\ttoggle\t~00") == .corruptedControl(raw: "C\ttoggle\t~00"))
        #expect(Messages.parseIncoming("R\t0a1b2c3d4e\t0") == .corruptedControl(raw: "R\t0a1b2c3d4e\t0"))
        #expect(Messages.parseIncoming("E (link) descartada (crc): foo") == .deviceLog("E (link) descartada (crc): foo"))
        #expect(Messages.parseIncoming("W (123) ble: connected") == .deviceLog("W (123) ble: connected"))
        #expect(Messages.parseIncoming("Guru Meditation Error: Core 0") == .deviceLog("Guru Meditation Error: Core 0"))
        #expect(Messages.parseIncoming("I (100) boot: normal log") == .ignored)
    }
}
