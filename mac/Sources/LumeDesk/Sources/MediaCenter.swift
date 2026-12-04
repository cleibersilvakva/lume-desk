import AppKit
import ApplicationServices
import CoreAudio
import Foundation

// MARK: - Unified Media Models

public enum MediaSource: Equatable {
    case spotify
    case appleMusic
    case vlc
    case browser(bundleID: String, name: String)
    case generic(bundleID: String, name: String)
    case none

    public var displayName: String {
        switch self {
        case .spotify: return "Spotify"
        case .appleMusic: return "Apple Music"
        case .vlc: return "VLC"
        case .browser(_, let name): return name
        case .generic(_, let name): return name
        case .none: return ""
        }
    }

    public var bundleID: String? {
        switch self {
        case .spotify: return "com.spotify.client"
        case .appleMusic: return "com.apple.Music"
        case .vlc: return "org.videolan.vlc"
        case .browser(let id, _): return id
        case .generic(let id, _): return id
        case .none: return nil
        }
    }
}

public struct MediaTrack: Equatable {
    public let source: MediaSource
    public let state: PlaybackState
    public let title: String
    public let artist: String
    public let album: String
    public let cover: CoverSource

    public init(
        source: MediaSource,
        state: PlaybackState,
        title: String,
        artist: String,
        album: String,
        cover: CoverSource
    ) {
        self.source = source
        self.state = state
        self.title = title
        self.artist = artist
        self.album = album
        self.cover = cover
    }

    public static let idle = MediaTrack(
        source: .none,
        state: .stopped,
        title: "",
        artist: "",
        album: "",
        cover: .none
    )

    public var protocolLine: String {
        guard source != .none, state != .stopped else {
            return Messages.stoppedMusic
        }
        return Messages.music(
            state: state,
            title: title,
            artist: artist,
            album: album,
            artId: cover.id
        )
    }

    public var menuSummary: String {
        guard source != .none, state != .stopped else {
            return "Nenhuma mídia tocando"
        }
        let icon = (state == .paused) ? "❚❚" : "♫"
        let srcName = source.displayName
        if title.isEmpty {
            return "\(icon) \(srcName)"
        }
        let base = artist.isEmpty ? title : "\(title) — \(artist)"
        return srcName.isEmpty ? "\(icon) \(base)" : "\(icon) \(base) (\(srcName))"
    }
}

// MARK: - CoreAudio Active Output Detector (public macOS 14.2+ API)

public struct ActiveAudioApp: Equatable {
    public let bundleID: String
    public let name: String

    public init(bundleID: String, name: String) {
        self.bundleID = bundleID
        self.name = name
    }
}

public enum CoreAudioMonitor {
    private static let ignoredSystemBundles: Set<String> = [
        "com.apple.AirPlayXPCHelper",
        "com.apple.audio.Core-Audio-Driver-Service",
        "com.apple.mediaremoted",
        "com.apple.controlstrip",
        "com.apple.cmio.ContinuityCaptureAgent",
        "com.apple.universalaccessd",
        "com.apple.TelephonyUtilities",
        "com.apple.avconferenced",
        "com.apple.cloudpaird",
        "com.apple.controlcenter",
        "systemsoundserverd",
        "com.apple.CoreSpeech",
        "com.apple.accessibility.heard",
        "com.apple.SiriNCService",
        "com.apple.assistantd",
        "com.apple.loginwindow",
        "com.apple.PowerChime",
        "com.apple.notificationcenterui",
        "com.apple.WindowServer",
        "com.lumedesk.mac"
    ]

    /// Returns apps currently outputting audio through macOS CoreAudio (zero extra permissions).
    public static func activeAudioApps() -> [ActiveAudioApp] {
        guard #available(macOS 14.2, *) else {
            return []
        }

        var listAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &listAddr,
            0,
            nil,
            &dataSize
        ) == noErr, dataSize > 0 else {
            return []
        }

        let count = Int(dataSize) / MemoryLayout<AudioObjectID>.size
        var ids = [AudioObjectID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &listAddr,
            0,
            nil,
            &dataSize,
            &ids
        ) == noErr else {
            return []
        }

        var seen = Set<String>()
        var results: [ActiveAudioApp] = []

        for objID in ids {
            var runAddr = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyIsRunningOutput,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var isRunning: UInt32 = 0
            var runSize = UInt32(MemoryLayout<UInt32>.size)
            guard AudioObjectGetPropertyData(objID, &runAddr, 0, nil, &runSize, &isRunning) == noErr,
                  isRunning != 0 else {
                continue
            }

            var pidAddr = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyPID,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var pid: pid_t = 0
            var pidSize = UInt32(MemoryLayout<pid_t>.size)
            _ = AudioObjectGetPropertyData(objID, &pidAddr, 0, nil, &pidSize, &pid)

            var bundleAddr = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyBundleID,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var cfBundle: Unmanaged<CFString>?
            var bundleSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            let bStatus = AudioObjectGetPropertyData(objID, &bundleAddr, 0, nil, &bundleSize, &cfBundle)
            let rawBundle = (bStatus == noErr ? cfBundle?.takeRetainedValue() as String? : nil) ?? ""

            let runningApp = (pid > 0) ? NSRunningApplication(processIdentifier: pid) : nil
            let rawName = runningApp?.localizedName ?? ""

            guard let normalized = normalizeAudioApp(rawBundleID: rawBundle, localizedName: rawName) else {
                continue
            }
            if seen.insert(normalized.bundleID).inserted {
                results.append(normalized)
            }
        }
        return results
    }

    public static func normalizeAudioApp(rawBundleID: String, localizedName: String) -> ActiveAudioApp? {
        guard !rawBundleID.isEmpty else { return nil }
        if ignoredSystemBundles.contains(rawBundleID) {
            return nil
        }

        // Safari renders audio inside com.apple.WebKit.GPU ("Safari Graphics and Media")
        if rawBundleID == "com.apple.WebKit.GPU" {
            if localizedName.localizedCaseInsensitiveContains("Safari") {
                return ActiveAudioApp(bundleID: "com.apple.Safari", name: "Safari")
            }
            return nil
        }

        // Normalize Chromium / Firefox helper bundle IDs to their parent app
        let helperMappings: [(prefix: String, bundleID: String, name: String)] = [
            ("com.google.Chrome", "com.google.Chrome", "Google Chrome"),
            ("com.brave.Browser", "com.brave.Browser", "Brave"),
            ("com.microsoft.edgemac", "com.microsoft.edgemac", "Microsoft Edge"),
            ("company.thebrowser.Browser", "company.thebrowser.Browser", "Arc"),
            ("com.operasoftware.Opera", "com.operasoftware.Opera", "Opera"),
            ("com.vivaldi.Vivaldi", "com.vivaldi.Vivaldi", "Vivaldi"),
            ("org.mozilla.firefox", "org.mozilla.firefox", "Firefox"),
            ("org.mozilla.plugincontainer", "org.mozilla.firefox", "Firefox"),
            ("com.spotify.client", "com.spotify.client", "Spotify"),
            ("com.apple.Music", "com.apple.Music", "Apple Music"),
            ("org.videolan.vlc", "org.videolan.vlc", "VLC")
        ]

        for mapping in helperMappings {
            if rawBundleID == mapping.prefix || rawBundleID.hasPrefix(mapping.prefix + ".") {
                return ActiveAudioApp(bundleID: mapping.bundleID, name: mapping.name)
            }
        }

        let displayName = localizedName.isEmpty ? rawBundleID : localizedName
        return ActiveAudioApp(bundleID: rawBundleID, name: displayName)
    }
}

// MARK: - Pure Browser Media Parser (unit-testable)

public struct BrowserTab: Equatable {
    public let title: String
    public let url: String

    public init(title: String, url: String) {
        self.title = title
        self.url = url
    }
}

public struct YouTubeOEmbed: Equatable {
    public let title: String
    public let author: String
    public let thumbnailURL: String?

    public init(title: String, author: String, thumbnailURL: String?) {
        self.title = title
        self.author = author
        self.thumbnailURL = thumbnailURL
    }
}

public enum BrowserMediaParser {
    private static let leadingBadgeRegex = try! NSRegularExpression(pattern: "^\\(\\d+\\+?\\)\\s*")

    private static let knownMediaHosts: [String] = [
        "youtube.com",
        "youtu.be",
        "music.youtube.com",
        "soundcloud.com",
        "open.spotify.com",
        "music.apple.com",
        "deezer.com",
        "twitch.tv",
        "vimeo.com",
        "netflix.com",
        "tidal.com",
        "bandcamp.com",
        "mixcloud.com",
        "podcasts.apple.com",
        "primevideo.com",
        "disneyplus.com",
        "play.max.com",
        "globoplay.globo.com"
    ]

    private static let siteSuffixes: [(suffix: String, artist: String)] = [
        (" - YouTube Music", "YouTube Music"),
        (" — YouTube Music", "YouTube Music"),
        (" - YouTube", "YouTube"),
        (" — YouTube", "YouTube"),
        (" | SoundCloud", "SoundCloud"),
        (" - SoundCloud", "SoundCloud"),
        (" - Twitch", "Twitch"),
        (" on Vimeo", "Vimeo"),
        (" - Netflix", "Netflix"),
        (" – Spotify", "Spotify Web"),
        (" - Spotify", "Spotify Web"),
        (" - Apple Music", "Apple Music"),
        (" - Deezer", "Deezer")
    ]

    /// Extracts an 11-character YouTube video ID from watch, music, shorts, live, embed, or youtu.be URLs.
    public static func extractYouTubeVideoID(from urlString: String) -> String? {
        guard let components = URLComponents(string: urlString),
              let host = components.host?.lowercased() else {
            return nil
        }

        let candidate: String?
        if host == "youtu.be" || host == "www.youtu.be" {
            let seg = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                .split(separator: "/").first.map(String.init)
            candidate = seg
        } else if host == "youtube.com" || host.hasSuffix(".youtube.com") {
            let path = components.path
            if path.hasPrefix("/watch") {
                candidate = components.queryItems?.first(where: { $0.name == "v" })?.value
            } else if path.hasPrefix("/shorts/") || path.hasPrefix("/live/") || path.hasPrefix("/embed/") {
                let parts = path.split(separator: "/")
                candidate = parts.count >= 2 ? String(parts[1]) : nil
            } else {
                candidate = nil
            }
        } else {
            candidate = nil
        }

        guard let id = candidate, isValidYouTubeID(id) else {
            return nil
        }
        return id
    }

    private static func isValidYouTubeID(_ id: String) -> Bool {
        guard id.utf8.count == 11 else { return false }
        for b in id.utf8 {
            let ok = (b >= 0x30 && b <= 0x39)
                || (b >= 0x41 && b <= 0x5A)
                || (b >= 0x61 && b <= 0x7A)
                || b == 0x2D || b == 0x5F
            if !ok { return false }
        }
        return true
    }

    public static func youtubeThumbnailURL(videoID: String) -> String {
        "https://i.ytimg.com/vi/\(videoID)/hqdefault.jpg"
    }

    public static func isKnownMediaURL(_ urlString: String) -> Bool {
        if extractYouTubeVideoID(from: urlString) != nil {
            return true
        }
        guard let url = URL(string: urlString), let host = url.host?.lowercased() else {
            return false
        }
        // Exclude bare YouTube homepage when no video is open
        if host == "youtube.com" || host == "www.youtube.com" || host == "m.youtube.com" {
            return false
        }
        return knownMediaHosts.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    public static func cleanBrowserTitle(_ rawTitle: String, urlString: String) -> (title: String, artist: String) {
        let ns = rawTitle as NSString
        var title = leadingBadgeRegex.stringByReplacingMatches(
            in: rawTitle,
            range: NSRange(location: 0, length: ns.length),
            withTemplate: ""
        ).trimmingCharacters(in: .whitespacesAndNewlines)

        var artist = ""
        for entry in siteSuffixes {
            if title.hasSuffix(entry.suffix) {
                title = String(title.dropLast(entry.suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                artist = entry.artist
                break
            }
        }

        if artist.isEmpty, let host = URL(string: urlString)?.host?.lowercased() {
            if host.hasPrefix("music.youtube.") {
                artist = "YouTube Music"
            } else if host.contains("youtube.") || host.contains("youtu.be") {
                artist = "YouTube"
            } else {
                artist = host.replacingOccurrences(of: "www.", with: "")
            }
        }

        return (title, artist)
    }

    public static func pickBestTab(from tabs: [BrowserTab], browserIsAudible: Bool) -> BrowserTab? {
        guard !tabs.isEmpty else { return nil }
        // Index 0 is always the frontmost window's active tab.
        if isKnownMediaURL(tabs[0].url) {
            return tabs[0]
        }
        if let mediaTab = tabs.first(where: { isKnownMediaURL($0.url) }) {
            return mediaTab
        }
        return browserIsAudible ? tabs[0] : nil
    }

    public static func parseYouTubeOEmbed(_ data: Data) -> YouTubeOEmbed? {
        struct Payload: Decodable {
            let title: String?
            let author_name: String?
            let thumbnail_url: String?
        }
        guard let decoded = try? JSONDecoder().decode(Payload.self, from: data),
              let title = decoded.title, !title.isEmpty else {
            return nil
        }
        return YouTubeOEmbed(
            title: title,
            author: decoded.author_name ?? "YouTube",
            thumbnailURL: decoded.thumbnail_url
        )
    }
}

// MARK: - Pure Source Arbitrator (unit-testable)

public enum MediaArbitrator {
    /// Picks the active track among all candidates.
    /// Priority:
    /// 1. Any `playing` track whose bundleID is actively outputting audio in CoreAudio (prefers sticky active source).
    /// 2. Any other `playing` track (prefers sticky active source).
    /// 3. Paused track matching `lastActiveSource`.
    /// 4. Any paused track.
    /// 5. `.idle`.
    public static func selectWinner(
        candidates: [MediaTrack],
        activeAudioBundleIDs: Set<String>,
        lastActiveSource: MediaSource
    ) -> MediaTrack {
        let playing = candidates.filter { $0.state == .playing && $0.source != .none }
        if !playing.isEmpty {
            let audiblePlaying = playing.filter { track in
                guard let bid = track.source.bundleID else { return false }
                return activeAudioBundleIDs.contains(bid)
            }
            let pool = audiblePlaying.isEmpty ? playing : audiblePlaying
            if let sticky = pool.first(where: { $0.source == lastActiveSource }) {
                return sticky
            }
            return pool[0]
        }

        let paused = candidates.filter { $0.state == .paused && $0.source != .none }
        if !paused.isEmpty {
            if let sticky = paused.first(where: { $0.source == lastActiveSource }) {
                return sticky
            }
            return paused[0]
        }

        return .idle
    }
}

// MARK: - Non-blocking AppleScript Authorization Helper

final class AutomationGate {
    private let bundleID: String
    private let authQueue = DispatchQueue(label: "com.lumedesk.mac.automation.gate", qos: .utility)
    private static let deniedRetryInterval: TimeInterval = 60.0

    private var isChecking = false
    private(set) var isAuthorized = false
    private var lastDeniedAt: Date?
    private var lastLoggedCode: Int = 0

    var onAuthorized: (() -> Void)?
    var onDenied: (() -> Void)?

    init(bundleID: String) {
        self.bundleID = bundleID
    }

    func resetBackoff() {
        lastDeniedAt = nil
    }

    func markDenied() {
        isAuthorized = false
        lastDeniedAt = Date()
        onDenied?()
    }

    func ensureAuthorized(askUser: Bool, forceRetry: Bool = false) -> Bool {
        if isAuthorized { return true }
        if !forceRetry, let deniedAt = lastDeniedAt,
           Date().timeIntervalSince(deniedAt) < Self.deniedRetryInterval {
            return false
        }
        guard !isChecking else { return false }
        isChecking = true

        let targetBundle = bundleID
        authQueue.async { [weak self] in
            let targetDesc = NSAppleEventDescriptor(bundleIdentifier: targetBundle)
            var aeDesc = AEDesc()
            let copyStatus = AEDuplicateDesc(targetDesc.aeDesc, &aeDesc)
            let status: OSStatus
            if copyStatus == noErr {
                status = AEDeterminePermissionToAutomateTarget(
                    &aeDesc,
                    AEEventClass(typeWildCard),
                    AEEventID(typeWildCard),
                    askUser
                )
                AEDisposeDesc(&aeDesc)
            } else {
                status = OSStatus(copyStatus)
            }

            DispatchQueue.main.async {
                guard let self else { return }
                self.isChecking = false
                if status == noErr {
                    self.isAuthorized = true
                    self.lastDeniedAt = nil
                    self.lastLoggedCode = 0
                    self.onAuthorized?()
                } else if status == OSStatus(-1743) {
                    self.isAuthorized = false
                    self.lastDeniedAt = Date()
                    if self.lastLoggedCode != Int(status) {
                        self.lastLoggedCode = Int(status)
                        Log.shared.warning("mídia: sem permissão de Automação para \(targetBundle) (-1743)", category: "spotify")
                    }
                    self.onDenied?()
                }
            }
        }
        return false
    }
}

// MARK: - Apple Music Client

final class AppleMusicClient {
    static let bundleID = "com.apple.Music"

    private let gate = AutomationGate(bundleID: bundleID)
    private let queryScript: NSAppleScript?
    private let artworkScript: NSAppleScript?
    private let prevScript: NSAppleScript?
    private let toggleScript: NSAppleScript?
    private let nextScript: NSAppleScript?

    private let session: URLSession
    private var distributedObserver: NSObjectProtocol?

    private var cachedTrackKey: String = ""
    private var cachedCover: CoverSource = .none
    private var itunesLookupInFlightKey: String?

    var onUpdate: (() -> Void)?

    init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 10
        cfg.timeoutIntervalForResource = 10
        self.session = URLSession(configuration: cfg)

        self.queryScript = Self.compile("""
            tell application id "com.apple.Music"
                with timeout of 5 seconds
                    set pstate to (player state as text)
                    if pstate is "stopped" then return {pstate, "", "", ""}
                    set trk to current track
                    return {pstate, name of trk, artist of trk, album of trk}
                end timeout
            end tell
            """)
        self.artworkScript = Self.compile("""
            tell application id "com.apple.Music"
                with timeout of 5 seconds
                    if (count of artworks of current track) > 0 then
                        return raw data of artwork 1 of current track
                    end if
                    return ""
                end timeout
            end tell
            """)
        self.prevScript = Self.compile("""
            tell application id "com.apple.Music"
                with timeout of 5 seconds
                    previous track
                end timeout
            end tell
            """)
        self.toggleScript = Self.compile("""
            tell application id "com.apple.Music"
                with timeout of 5 seconds
                    playpause
                end timeout
            end tell
            """)
        self.nextScript = Self.compile("""
            tell application id "com.apple.Music"
                with timeout of 5 seconds
                    next track
                end timeout
            end tell
            """)

        gate.onAuthorized = { [weak self] in
            self?.onUpdate?()
        }
    }

    deinit {
        stop()
    }

    private static func compile(_ src: String) -> NSAppleScript? {
        guard let script = NSAppleScript(source: src) else { return nil }
        var err: NSDictionary?
        script.compileAndReturnError(&err)
        return script
    }

    func start() {
        guard distributedObserver == nil else { return }
        distributedObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.apple.Music.playerInfo"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.onUpdate?()
        }
    }

    func stop() {
        if let obs = distributedObserver {
            DistributedNotificationCenter.default().removeObserver(obs)
            distributedObserver = nil
        }
    }

    var isRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).isEmpty
    }

    func recheckPermission() {
        gate.resetBackoff()
    }

    func poll(forcePermissionRetry: Bool = false) -> MediaTrack? {
        guard isRunning else { return nil }
        guard gate.ensureAuthorized(askUser: true, forceRetry: forcePermissionRetry) else {
            return nil
        }
        guard let script = queryScript else { return nil }
        var err: NSDictionary?
        let desc = script.executeAndReturnError(&err)
        if let err {
            let code = (err[NSAppleScript.errorNumber] as? Int) ?? 0
            if code == -1743 {
                gate.markDenied()
            }
            return nil
        }

        let rawState = desc.atIndex(1)?.stringValue?.lowercased() ?? "stopped"
        let state = PlaybackState(rawValue: rawState) ?? .stopped
        guard state != .stopped else { return nil }

        let title = desc.atIndex(2)?.stringValue ?? ""
        let artist = desc.atIndex(3)?.stringValue ?? ""
        let album = desc.atIndex(4)?.stringValue ?? ""
        let trackKey = "\(title)\t\(artist)\t\(album)"

        if trackKey != cachedTrackKey {
            cachedTrackKey = trackKey
            cachedCover = fetchEmbeddedArtwork()
            if cachedCover == .none, !title.isEmpty {
                lookupITunesArtworkAsync(trackKey: trackKey, title: title, artist: artist)
            }
        }

        return MediaTrack(
            source: .appleMusic,
            state: state,
            title: title,
            artist: artist,
            album: album,
            cover: cachedCover
        )
    }

    func sendCommand(_ command: MediaCommand) {
        guard isRunning, gate.ensureAuthorized(askUser: true) else { return }
        Log.shared.info("botão: \(command.rawValue) (Apple Music)", category: "spotify")
        let script: NSAppleScript?
        switch command {
        case .prev: script = prevScript
        case .toggle: script = toggleScript
        case .next: script = nextScript
        }
        var err: NSDictionary?
        script?.executeAndReturnError(&err)
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(300)) { [weak self] in
            self?.onUpdate?()
        }
    }

    private func fetchEmbeddedArtwork() -> CoverSource {
        guard let artScript = artworkScript else { return .none }
        var err: NSDictionary?
        let desc = artScript.executeAndReturnError(&err)
        guard err == nil else { return .none }
        let data = desc.data
        guard data.count > 16 else { return .none }
        return CoverSource.fromImageData(data)
    }

    private func lookupITunesArtworkAsync(trackKey: String, title: String, artist: String) {
        guard itunesLookupInFlightKey != trackKey else { return }
        itunesLookupInFlightKey = trackKey
        let term = "\(artist) \(title)".trimmingCharacters(in: .whitespacesAndNewlines)
        guard let encoded = term.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://itunes.apple.com/search?term=\(encoded)&entity=song&limit=1") else {
            return
        }

        session.dataTask(with: url) { [weak self] data, _, _ in
            struct Resp: Decodable {
                struct Item: Decodable { let artworkUrl100: String? }
                let results: [Item]
            }
            guard let data,
                  let resp = try? JSONDecoder().decode(Resp.self, from: data),
                  let art100 = resp.results.first?.artworkUrl100 else {
                return
            }
            let art600 = art100.replacingOccurrences(of: "100x100bb", with: "600x600bb")
            let cover = CoverSource.fromURL(art600)
            guard cover != .none else { return }

            DispatchQueue.main.async {
                guard let self, self.cachedTrackKey == trackKey else { return }
                self.cachedCover = cover
                self.onUpdate?()
            }
        }.resume()
    }
}

// MARK: - VLC Client

final class VLCMediaClient {
    static let bundleID = "org.videolan.vlc"

    private let gate = AutomationGate(bundleID: bundleID)
    private let queryScript: NSAppleScript?
    private let prevScript: NSAppleScript?
    private let toggleScript: NSAppleScript?
    private let nextScript: NSAppleScript?

    var onUpdate: (() -> Void)?

    init() {
        self.queryScript = Self.compile("""
            tell application id "org.videolan.vlc"
                with timeout of 3 seconds
                    set isPl to playing
                    set nm to name of current item
                    return {isPl, nm}
                end timeout
            end tell
            """)
        self.prevScript = Self.compile("""
            tell application id "org.videolan.vlc" to previous
            """)
        self.toggleScript = Self.compile("""
            tell application id "org.videolan.vlc" to play
            """)
        self.nextScript = Self.compile("""
            tell application id "org.videolan.vlc" to next
            """)
        gate.onAuthorized = { [weak self] in
            self?.onUpdate?()
        }
    }

    private static func compile(_ src: String) -> NSAppleScript? {
        guard let script = NSAppleScript(source: src) else { return nil }
        var err: NSDictionary?
        script.compileAndReturnError(&err)
        return script
    }

    var isRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).isEmpty
    }

    func recheckPermission() {
        gate.resetBackoff()
    }

    func poll(forcePermissionRetry: Bool = false) -> MediaTrack? {
        guard isRunning else { return nil }
        guard gate.ensureAuthorized(askUser: true, forceRetry: forcePermissionRetry) else {
            return nil
        }
        guard let script = queryScript else { return nil }
        var err: NSDictionary?
        let desc = script.executeAndReturnError(&err)
        if let err {
            let code = (err[NSAppleScript.errorNumber] as? Int) ?? 0
            if code == -1743 { gate.markDenied() }
            return nil
        }

        let isPlaying = desc.atIndex(1)?.booleanValue ?? false
        let name = desc.atIndex(2)?.stringValue ?? ""
        guard !name.isEmpty else { return nil }

        return MediaTrack(
            source: .vlc,
            state: isPlaying ? .playing : .paused,
            title: name,
            artist: "VLC",
            album: "",
            cover: .none
        )
    }

    func sendCommand(_ command: MediaCommand) {
        guard isRunning, gate.ensureAuthorized(askUser: true) else { return }
        Log.shared.info("botão: \(command.rawValue) (VLC)", category: "spotify")
        let script: NSAppleScript?
        switch command {
        case .prev: script = prevScript
        case .toggle: script = toggleScript
        case .next: script = nextScript
        }
        var err: NSDictionary?
        script?.executeAndReturnError(&err)
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(300)) { [weak self] in
            self?.onUpdate?()
        }
    }
}

// MARK: - Browser Media Client (Chrome, Safari, Brave, Edge, Arc)

final class BrowserMediaClient {
    struct BrowserSpec {
        let bundleID: String
        let displayName: String
        let isSafari: Bool
    }

    static let supportedBrowsers: [BrowserSpec] = [
        BrowserSpec(bundleID: "com.google.Chrome", displayName: "Google Chrome", isSafari: false),
        BrowserSpec(bundleID: "com.apple.Safari", displayName: "Safari", isSafari: true),
        BrowserSpec(bundleID: "com.brave.Browser", displayName: "Brave", isSafari: false),
        BrowserSpec(bundleID: "com.microsoft.edgemac", displayName: "Microsoft Edge", isSafari: false),
        BrowserSpec(bundleID: "company.thebrowser.Browser", displayName: "Arc", isSafari: false)
    ]

    private var gates: [String: AutomationGate] = [:]
    private var scripts: [String: NSAppleScript] = [:]
    private var oembedCache: [String: YouTubeOEmbed] = [:]
    private var oembedInFlight = Set<String>()
    private let session: URLSession

    var onUpdate: (() -> Void)?

    init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 10
        cfg.timeoutIntervalForResource = 10
        self.session = URLSession(configuration: cfg)

        for spec in Self.supportedBrowsers {
            let gate = AutomationGate(bundleID: spec.bundleID)
            gate.onAuthorized = { [weak self] in
                self?.onUpdate?()
            }
            gates[spec.bundleID] = gate

            let src: String
            if spec.isSafari {
                src = """
                    tell application id "\(spec.bundleID)"
                        with timeout of 3 seconds
                            if (count of windows) = 0 then return {}
                            set outList to {}
                            try
                                set frontTab to current tab of front window
                                set end of outList to {(name of frontTab), (URL of frontTab)}
                            end try
                            repeat with w in windows
                                repeat with t in tabs of w
                                    try
                                        set end of outList to {(name of t), (URL of t)}
                                    end try
                                end repeat
                            end repeat
                            return outList
                        end timeout
                    end tell
                    """
            } else {
                src = """
                    tell application id "\(spec.bundleID)"
                        with timeout of 3 seconds
                            if (count of windows) = 0 then return {}
                            set outList to {}
                            try
                                set frontTab to active tab of front window
                                set end of outList to {(title of frontTab), (URL of frontTab)}
                            end try
                            repeat with w in windows
                                repeat with t in tabs of w
                                    try
                                        set end of outList to {(title of t), (URL of t)}
                                    end try
                                end repeat
                            end repeat
                            return outList
                        end timeout
                    end tell
                    """
            }
            if let script = NSAppleScript(source: src) {
                var err: NSDictionary?
                script.compileAndReturnError(&err)
                scripts[spec.bundleID] = script
            }
        }
    }

    func recheckPermissions() {
        for gate in gates.values {
            gate.resetBackoff()
        }
    }

    /// Queries running browsers that are actively outputting audio (or were the last active media source).
    func poll(activeAudioBundleIDs: Set<String>, stickyBrowserBundleID: String?) -> [MediaTrack] {
        var tracks: [MediaTrack] = []

        for spec in Self.supportedBrowsers {
            let isRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: spec.bundleID).isEmpty
            guard isRunning else { continue }

            let isAudible = activeAudioBundleIDs.contains(spec.bundleID)
            let isSticky = (stickyBrowserBundleID == spec.bundleID)
            guard isAudible || isSticky else { continue }

            guard let gate = gates[spec.bundleID] else { continue }
            guard gate.ensureAuthorized(askUser: isAudible) else {
                // Even without Automation permission, if audible we still know the browser is playing.
                if isAudible {
                    tracks.append(MediaTrack(
                        source: .browser(bundleID: spec.bundleID, name: spec.displayName),
                        state: .playing,
                        title: spec.displayName,
                        artist: "NAVEGADOR",
                        album: "",
                        cover: .none
                    ))
                }
                continue
            }

            let tabs = readTabs(for: spec.bundleID)
            guard let chosen = BrowserMediaParser.pickBestTab(from: tabs, browserIsAudible: isAudible) else {
                continue
            }

            let state: PlaybackState = isAudible ? .playing : .paused
            let cleaned = BrowserMediaParser.cleanBrowserTitle(chosen.title, urlString: chosen.url)

            var title = cleaned.title.isEmpty ? spec.displayName : cleaned.title
            var artist = cleaned.artist
            var cover: CoverSource = .none
            var album = spec.displayName

            if let videoID = BrowserMediaParser.extractYouTubeVideoID(from: chosen.url) {
                let thumbURL = BrowserMediaParser.youtubeThumbnailURL(videoID: videoID)
                cover = CoverSource.fromURL(thumbURL)
                album = chosen.url.lowercased().contains("music.youtube.") ? "YouTube Music" : "YouTube"

                if let meta = oembedCache[videoID] {
                    title = meta.title
                    artist = meta.author
                    if let metaThumb = meta.thumbnailURL, !metaThumb.isEmpty {
                        cover = CoverSource.fromURL(metaThumb)
                    }
                } else {
                    fetchYouTubeOEmbedAsync(videoID: videoID)
                }
            }

            tracks.append(MediaTrack(
                source: .browser(bundleID: spec.bundleID, name: spec.displayName),
                state: state,
                title: title,
                artist: artist,
                album: album,
                cover: cover
            ))
        }

        return tracks
    }

    private func readTabs(for bundleID: String) -> [BrowserTab] {
        guard let script = scripts[bundleID] else { return [] }
        var err: NSDictionary?
        let desc = script.executeAndReturnError(&err)
        if let err {
            let code = (err[NSAppleScript.errorNumber] as? Int) ?? 0
            if code == -1743 {
                gates[bundleID]?.markDenied()
            }
            return []
        }

        let count = desc.numberOfItems
        guard count > 0 else { return [] }
        var tabs: [BrowserTab] = []
        tabs.reserveCapacity(count)

        for idx in 1...count {
            guard let pair = desc.atIndex(idx), pair.numberOfItems >= 2 else { continue }
            let title = pair.atIndex(1)?.stringValue ?? ""
            let url = pair.atIndex(2)?.stringValue ?? ""
            if !url.isEmpty {
                tabs.append(BrowserTab(title: title, url: url))
            }
        }
        return tabs
    }

    private func fetchYouTubeOEmbedAsync(videoID: String) {
        guard !oembedInFlight.contains(videoID) else { return }
        oembedInFlight.insert(videoID)

        guard let url = URL(string: "https://www.youtube.com/oembed?url=https://www.youtube.com/watch?v=\(videoID)&format=json") else {
            oembedInFlight.remove(videoID)
            return
        }

        session.dataTask(with: url) { [weak self] data, _, _ in
            let parsed = data.flatMap { BrowserMediaParser.parseYouTubeOEmbed($0) }
            DispatchQueue.main.async {
                guard let self else { return }
                self.oembedInFlight.remove(videoID)
                if let parsed {
                    if self.oembedCache.count > 64 {
                        self.oembedCache.removeAll(keepingCapacity: true)
                    }
                    self.oembedCache[videoID] = parsed
                    self.onUpdate?()
                }
            }
        }.resume()
    }
}

// MARK: - Native HID Media Key Poster (for browsers & generic macOS players)

public enum MediaKeyPoster {
    // <IOKit/hidsystem/ev_keymap.h> NX_KEYTYPE constants
    private static let keyPlay: Int32 = 16      // NX_KEYTYPE_PLAY
    private static let keyNext: Int32 = 17      // NX_KEYTYPE_NEXT
    private static let keyPrevious: Int32 = 18  // NX_KEYTYPE_PREVIOUS

    public static var isAccessibilityTrusted: Bool {
        AXIsProcessTrusted()
    }

    public static func send(_ command: MediaCommand) {
        let keyCode: Int32
        switch command {
        case .toggle: keyCode = keyPlay
        case .next: keyCode = keyNext
        case .prev: keyCode = keyPrevious
        }

        postKey(keyCode: keyCode, keyDown: true)
        postKey(keyCode: keyCode, keyDown: false)
    }

    private static func postKey(keyCode: Int32, keyDown: Bool) {
        let flags: Int32 = keyDown ? 0x0A : 0x0B
        let data1 = Int((keyCode << 16) | (flags << 8))
        let event = NSEvent.otherEvent(
            with: .systemDefined,
            location: .zero,
            modifierFlags: NSEvent.ModifierFlags(rawValue: keyDown ? 0xA00 : 0xB00),
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            subtype: 8,
            data1: data1,
            data2: -1
        )
        event?.cgEvent?.post(tap: .cghidEventTap)
    }
}

// MARK: - Universal MediaCenter

/// Aggregates Spotify, Apple Music, VLC, browsers (YouTube / YouTube Music / etc.), and generic
/// CoreAudio active-output apps into a single Now Playing stream for the gadget.
/// All public methods must be called on the main thread.
public final class MediaCenter {
    private let spotify = SpotifyClient()
    private let appleMusic = AppleMusicClient()
    private let vlc = VLCMediaClient()
    private let browsers = BrowserMediaClient()

    private var lastActiveSource: MediaSource = .none
    private var lastProtocolLineSent: String = ""
    private var isRefreshing: Bool = false

    public private(set) var currentTrack: MediaTrack = .idle
    public private(set) var lastProtocolLine: String = Messages.stoppedMusic

    /// Called on the main thread whenever the active track, cover, or protocol line changes.
    public var onTrackChange: ((MediaTrack, String) -> Void)?
    /// Called on the main thread whenever Spotify Automation permission status changes.
    public var onSpotifyPermissionStatusChange: ((PermissionStatus) -> Void)?

    public init() {
        spotify.onTrackChange = { [weak self] _, _ in
            self?.refresh(forcePermissionRetry: false)
        }
        spotify.onPermissionStatusChange = { [weak self] status in
            self?.onSpotifyPermissionStatusChange?(status)
        }
        appleMusic.onUpdate = { [weak self] in
            self?.refresh(forcePermissionRetry: false)
        }
        vlc.onUpdate = { [weak self] in
            self?.refresh(forcePermissionRetry: false)
        }
        browsers.onUpdate = { [weak self] in
            self?.refresh(forcePermissionRetry: false)
        }
    }

    public func start() {
        spotify.start()
        appleMusic.start()
        refresh(forcePermissionRetry: true)
    }

    public func stop() {
        spotify.stop()
        appleMusic.stop()
    }

    public func recheckPermissions() {
        appleMusic.recheckPermission()
        vlc.recheckPermission()
        browsers.recheckPermissions()
        refresh(forcePermissionRetry: true)
    }

    public func refresh(forcePermissionRetry: Bool = false) {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        spotify.refresh(forcePermissionRetry: forcePermissionRetry)

        let activeAudio = CoreAudioMonitor.activeAudioApps()
        let activeAudioIDs = Set(activeAudio.map(\.bundleID))

        var candidates: [MediaTrack] = []

        // 1. Spotify
        let sp = spotify.currentTrack
        if sp.isAppRunning && sp.state != .stopped {
            let cover: CoverSource = sp.artURL.isEmpty ? .none : CoverSource.fromURL(sp.artURL)
            candidates.append(MediaTrack(
                source: .spotify,
                state: sp.state,
                title: sp.title,
                artist: sp.artist,
                album: sp.album,
                cover: cover
            ))
        }

        // 2. Apple Music
        if let musicTrack = appleMusic.poll(forcePermissionRetry: forcePermissionRetry) {
            candidates.append(musicTrack)
        }

        // 3. VLC
        if let vlcTrack = vlc.poll(forcePermissionRetry: forcePermissionRetry) {
            candidates.append(vlcTrack)
        }

        // 4. Browsers (Chrome, Safari, Brave, Edge, Arc)
        let stickyBrowserID: String?
        if case .browser(let id, _) = lastActiveSource {
            stickyBrowserID = id
        } else {
            stickyBrowserID = nil
        }
        candidates.append(contentsOf: browsers.poll(
            activeAudioBundleIDs: activeAudioIDs,
            stickyBrowserBundleID: stickyBrowserID
        ))

        // 5. Generic CoreAudio fallback for any other app outputting audio (Podcasts, TV, Firefox, etc.)
        let handledIDs = Set(candidates.compactMap { $0.source.bundleID })
        for app in activeAudio where !handledIDs.contains(app.bundleID) {
            candidates.append(MediaTrack(
                source: .generic(bundleID: app.bundleID, name: app.name),
                state: .playing,
                title: app.name,
                artist: "REPRODUZINDO",
                album: "",
                cover: .none
            ))
        }

        let winner = MediaArbitrator.selectWinner(
            candidates: candidates,
            activeAudioBundleIDs: activeAudioIDs,
            lastActiveSource: lastActiveSource
        )

        if winner.source != .none {
            lastActiveSource = winner.source
        }

        applyWinner(winner)
    }

    public func sendCommand(_ command: MediaCommand) {
        let target = (currentTrack.source != .none) ? currentTrack.source : lastActiveSource

        switch target {
        case .spotify:
            spotify.sendCommand(command)
        case .appleMusic:
            appleMusic.sendCommand(command)
        case .vlc:
            vlc.sendCommand(command)
        case .browser(_, let name), .generic(_, let name):
            Log.shared.info("botão: \(command.rawValue) (\(name) via tecla de mídia)", category: "spotify")
            MediaKeyPoster.send(command)
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(450)) { [weak self] in
                self?.refresh(forcePermissionRetry: false)
            }
        case .none:
            Log.shared.info("botão: \(command.rawValue) (tecla de mídia global)", category: "spotify")
            MediaKeyPoster.send(command)
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(450)) { [weak self] in
                self?.refresh(forcePermissionRetry: false)
            }
        }
    }

    private func applyWinner(_ track: MediaTrack) {
        let line = track.protocolLine
        let changed = (line != lastProtocolLineSent) || (track != currentTrack)
        currentTrack = track
        lastProtocolLine = line

        if changed {
            if line != lastProtocolLineSent {
                lastProtocolLineSent = line
                let src = track.source.displayName.isEmpty ? "nenhuma" : track.source.displayName
                Log.shared.info("mídia (\(src)): \(track.state.rawValue) | \(track.title) - \(track.artist)", category: "spotify")
            }
            onTrackChange?(track, line)
        }
    }
}
