import Foundation
import Testing
@testable import LumeDesk

@Suite("Universal Media Tests")
struct MediaParserTests {

    @Test("Extracts YouTube video IDs from watch, music, shorts, live, embed, and youtu.be URLs")
    func youtubeVideoIDExtraction() {
        #expect(BrowserMediaParser.extractYouTubeVideoID(from: "https://www.youtube.com/watch?v=dQw4w9WgXcQ") == "dQw4w9WgXcQ")
        #expect(BrowserMediaParser.extractYouTubeVideoID(from: "https://music.youtube.com/watch?v=dQw4w9WgXcQ&list=RDAMVM") == "dQw4w9WgXcQ")
        #expect(BrowserMediaParser.extractYouTubeVideoID(from: "https://youtu.be/dQw4w9WgXcQ?t=42") == "dQw4w9WgXcQ")
        #expect(BrowserMediaParser.extractYouTubeVideoID(from: "https://www.youtube.com/shorts/abcDEF_12-3") == "abcDEF_12-3")
        #expect(BrowserMediaParser.extractYouTubeVideoID(from: "https://www.youtube.com/live/abcDEF_12-3?si=xyz") == "abcDEF_12-3")
        #expect(BrowserMediaParser.extractYouTubeVideoID(from: "https://www.youtube.com/") == nil)
        #expect(BrowserMediaParser.extractYouTubeVideoID(from: "https://example.com/watch?v=dQw4w9WgXcQ") == nil)
        #expect(BrowserMediaParser.extractYouTubeVideoID(from: "https://www.youtube.com/watch?v=short") == nil)
    }

    @Test("Cleans browser tab titles stripping notification badges and site suffixes")
    func browserTitleCleanup() {
        let yt = BrowserMediaParser.cleanBrowserTitle(
            "(3) Miles Davis - So What - YouTube",
            urlString: "https://www.youtube.com/watch?v=ylXk1LBvIqU"
        )
        #expect(yt.title == "Miles Davis - So What")
        #expect(yt.artist == "YouTube")

        let ytm = BrowserMediaParser.cleanBrowserTitle(
            "Kind of Blue - YouTube Music",
            urlString: "https://music.youtube.com/watch?v=ylXk1LBvIqU"
        )
        #expect(ytm.title == "Kind of Blue")
        #expect(ytm.artist == "YouTube Music")

        let sc = BrowserMediaParser.cleanBrowserTitle(
            "Jazz Mix | SoundCloud",
            urlString: "https://soundcloud.com/artist/jazz-mix"
        )
        #expect(sc.title == "Jazz Mix")
        #expect(sc.artist == "SoundCloud")
    }

    @Test("Picks active media tab first, then background media tab, then audible active tab")
    func pickBestTab() {
        let docs = BrowserTab(title: "Docs", url: "https://docs.swift.org")
        let yt = BrowserTab(title: "Jazz - YouTube", url: "https://www.youtube.com/watch?v=dQw4w9WgXcQ")

        #expect(BrowserMediaParser.pickBestTab(from: [docs, yt], browserIsAudible: true) == yt)
        #expect(BrowserMediaParser.pickBestTab(from: [yt, docs], browserIsAudible: false) == yt)
        #expect(BrowserMediaParser.pickBestTab(from: [docs], browserIsAudible: true) == docs)
        #expect(BrowserMediaParser.pickBestTab(from: [docs], browserIsAudible: false) == nil)
    }

    @Test("Parses YouTube oEmbed JSON payload")
    func youtubeOEmbedParsing() {
        let json = """
        {"title":"Autumn Leaves","author_name":"Bill Evans Trio","thumbnail_url":"https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg"}
        """.data(using: .utf8)!
        let parsed = BrowserMediaParser.parseYouTubeOEmbed(json)
        #expect(parsed?.title == "Autumn Leaves")
        #expect(parsed?.author == "Bill Evans Trio")
        #expect(parsed?.thumbnailURL == "https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg")
    }

    @Test("Normalizes CoreAudio helper processes and filters system daemons")
    func coreAudioNormalization() {
        #expect(CoreAudioMonitor.normalizeAudioApp(rawBundleID: "com.apple.WebKit.GPU", localizedName: "Safari Graphics and Media")
            == ActiveAudioApp(bundleID: "com.apple.Safari", name: "Safari"))
        #expect(CoreAudioMonitor.normalizeAudioApp(rawBundleID: "com.google.Chrome.helper", localizedName: "Google Chrome Helper")
            == ActiveAudioApp(bundleID: "com.google.Chrome", name: "Google Chrome"))
        #expect(CoreAudioMonitor.normalizeAudioApp(rawBundleID: "com.apple.controlcenter", localizedName: "Central de Controle") == nil)
        #expect(CoreAudioMonitor.normalizeAudioApp(rawBundleID: "com.apple.podcasts", localizedName: "Podcasts")
            == ActiveAudioApp(bundleID: "com.apple.podcasts", name: "Podcasts"))
    }

    @Test("Arbitrator prefers audible playing source over paused source and keeps sticky source on pause")
    func mediaArbitration() {
        let spPaused = MediaTrack(source: .spotify, state: .paused, title: "Sp", artist: "A", album: "", cover: .none)
        let ytPlaying = MediaTrack(
            source: .browser(bundleID: "com.google.Chrome", name: "Google Chrome"),
            state: .playing,
            title: "YT Video",
            artist: "Channel",
            album: "YouTube",
            cover: .none
        )
        let amPlaying = MediaTrack(source: .appleMusic, state: .playing, title: "AM", artist: "B", album: "", cover: .none)

        // Playing YouTube beats paused Spotify
        let w1 = MediaArbitrator.selectWinner(
            candidates: [spPaused, ytPlaying],
            activeAudioBundleIDs: ["com.google.Chrome"],
            lastActiveSource: .spotify
        )
        #expect(w1 == ytPlaying)

        // When both report playing, audible CoreAudio process wins
        let w2 = MediaArbitrator.selectWinner(
            candidates: [ytPlaying, amPlaying],
            activeAudioBundleIDs: ["com.apple.Music"],
            lastActiveSource: ytPlaying.source
        )
        #expect(w2 == amPlaying)

        // When all are paused, sticky lastActiveSource wins
        let amPaused = MediaTrack(source: .appleMusic, state: .paused, title: "AM", artist: "B", album: "", cover: .none)
        let w3 = MediaArbitrator.selectWinner(
            candidates: [spPaused, amPaused],
            activeAudioBundleIDs: [],
            lastActiveSource: .appleMusic
        )
        #expect(w3 == amPaused)
    }

    @Test("CoverSource.fromImageData generates valid 10-char lowercase hex ID and BLE clearBulk preserves priority")
    func coverDataIDAndBLEClearBulk() {
        let cover = CoverSource.fromImageData(Data([0x01, 0x02, 0x03, 0x04]))
        #expect(Messages.isValidArtId(cover.id))
        #expect(cover.id.count == 10)

        var q = BLEWriteQueue()
        q.enqueue(LineCodec.encode("S\t10\t20\t30"))
        q.enqueue(LineCodec.encode("A\t0123456789\t600\tAAAA"))
        q.enqueue(LineCodec.encode("A\t0123456789\t1200\tBBBB"))
        #expect(q.bulkCount == 2)
        q.clearBulk()
        #expect(q.bulkCount == 0)
        #expect(q.priorityCount == 1)
    }
}
