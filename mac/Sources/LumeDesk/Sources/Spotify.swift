import AppKit
import ApplicationServices
import Foundation

public struct SpotifyTrack: Equatable {
    public let state: PlaybackState
    public let title: String
    public let artist: String
    public let album: String
    public let artURL: String
    public let artID: String
    public let isAppRunning: Bool

    public static let closed = SpotifyTrack(
        state: .stopped,
        title: "",
        artist: "",
        album: "",
        artURL: "",
        artID: "",
        isAppRunning: false
    )

    public var protocolLine: String {
        guard isAppRunning, state != .stopped else {
            return Messages.stoppedMusic
        }
        return Messages.music(state: state, title: title, artist: artist, album: album, artId: artID)
    }

    public var menuSummary: String {
        guard isAppRunning else { return "Spotify fechado" }
        guard state != .stopped, !title.isEmpty else { return "Spotify parado" }
        let prefix = (state == .paused) ? "❚❚" : "♫"
        if artist.isEmpty {
            return "\(prefix) \(title)"
        }
        return "\(prefix) \(title) — \(artist)"
    }
}

/// Reads track metadata from the macOS Spotify app and dispatches playback commands.
/// All public methods must be called on the main thread (NSAppleScript requirement).
public final class SpotifyClient {
    public static let bundleIdentifier = "com.spotify.client"
    private static let automationDeniedError = -1743
    private static let deniedRetryInterval: TimeInterval = 60.0

    private let queryScript: NSAppleScript?
    private let prevScript: NSAppleScript?
    private let toggleScript: NSAppleScript?
    private let nextScript: NSAppleScript?

    private let authQueue = DispatchQueue(label: "com.lumedesk.mac.spotify.auth", qos: .utility)
    private var isCheckingAuth: Bool = false
    private var isAuthorized: Bool = false

    private var distributedObserver: NSObjectProtocol?
    private var lastLineSent: String = ""
    private var lastDeniedAt: Date?
    private var lastLoggedErrorCode: Int = 0

    public private(set) var currentTrack: SpotifyTrack = .closed
    public private(set) var lastProtocolLine: String = Messages.stoppedMusic

    /// Called on the main thread whenever the track/line changes.
    public var onTrackChange: ((SpotifyTrack, String) -> Void)?
    /// Called on the main thread whenever Automation permission status changes.
    public var onPermissionStatusChange: ((PermissionStatus) -> Void)?

    public init() {
        self.queryScript = Self.compile("""
            tell application id "com.spotify.client"
                with timeout of 5 seconds
                    set pstate to (player state as text)
                    if pstate is "stopped" then return {pstate, "", "", "", ""}
                    set trk to current track
                    return {pstate, name of trk, artist of trk, album of trk, artwork url of trk}
                end timeout
            end tell
            """)
        self.prevScript = Self.compile("""
            tell application id "com.spotify.client"
                with timeout of 5 seconds
                    previous track
                end timeout
            end tell
            """)
        self.toggleScript = Self.compile("""
            tell application id "com.spotify.client"
                with timeout of 5 seconds
                    playpause
                end timeout
            end tell
            """)
        self.nextScript = Self.compile("""
            tell application id "com.spotify.client"
                with timeout of 5 seconds
                    next track
                end timeout
            end tell
            """)
    }

    deinit {
        stop()
    }

    private static func compile(_ source: String) -> NSAppleScript? {
        guard let script = NSAppleScript(source: source) else { return nil }
        var errorDict: NSDictionary?
        script.compileAndReturnError(&errorDict)
        return script
    }

    public func start() {
        guard distributedObserver == nil else { return }
        distributedObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.spotify.client.PlaybackStateChanged"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refresh(forcePermissionRetry: false)
        }
        refresh(forcePermissionRetry: true)
    }

    public func stop() {
        if let obs = distributedObserver {
            DistributedNotificationCenter.default().removeObserver(obs)
            distributedObserver = nil
        }
    }

    public var isSpotifyRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleIdentifier).isEmpty
    }

    /// Queries Spotify if running, updates `currentTrack` and `lastProtocolLine`, and triggers `onTrackChange` on diff.
    public func refresh(forcePermissionRetry: Bool = false) {
        guard isSpotifyRunning else {
            applyTrack(.closed)
            return
        }

        if !forcePermissionRetry, let deniedAt = lastDeniedAt,
           Date().timeIntervalSince(deniedAt) < Self.deniedRetryInterval {
            applyTrack(.closed)
            return
        }

        if !isAuthorized {
            checkAutomationPermissionAsync(askUser: true)
            return
        }

        executeQueryOnMainThread()
    }

    private func checkAutomationPermissionAsync(askUser: Bool) {
        guard !isCheckingAuth else { return }
        isCheckingAuth = true

        authQueue.async { [weak self] in
            let targetDesc = NSAppleEventDescriptor(bundleIdentifier: Self.bundleIdentifier)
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
                self.isCheckingAuth = false
                if status == noErr {
                    self.isAuthorized = true
                    self.lastDeniedAt = nil
                    self.lastLoggedErrorCode = 0
                    self.onPermissionStatusChange?(.ok)
                    if self.isSpotifyRunning {
                        self.executeQueryOnMainThread()
                    }
                } else if status == OSStatus(-1743) {
                    self.isAuthorized = false
                    self.lastDeniedAt = Date()
                    self.onPermissionStatusChange?(.denied)
                    if self.lastLoggedErrorCode != Int(status) {
                        self.lastLoggedErrorCode = Int(status)
                        Log.shared.warning("spotify: sem permissão de Automação (\(status))", category: "spotify")
                    }
                    self.applyTrack(.closed)
                } else {
                    if self.lastLoggedErrorCode != Int(status) {
                        self.lastLoggedErrorCode = Int(status)
                        Log.shared.warning("spotify: verificação de Automação retornou \(status)", category: "spotify")
                    }
                    self.applyTrack(.closed)
                }
            }
        }
    }

    private func executeQueryOnMainThread() {
        guard isSpotifyRunning else {
            applyTrack(.closed)
            return
        }
        guard let script = queryScript else { return }
        var errorDict: NSDictionary?
        let descriptor = script.executeAndReturnError(&errorDict)

        if let errorDict {
            let code = (errorDict[NSAppleScript.errorNumber] as? Int) ?? 0
            let msg = (errorDict[NSAppleScript.errorMessage] as? String) ?? "erro desconhecido"
            if code != lastLoggedErrorCode {
                lastLoggedErrorCode = code
                Log.shared.warning("spotify: AppleScript erro \(code): \(msg)", category: "spotify")
            }
            if code == Self.automationDeniedError {
                isAuthorized = false
                lastDeniedAt = Date()
                onPermissionStatusChange?(.denied)
                applyTrack(.closed)
                return
            }
            applyTrack(.closed)
            return
        }

        lastLoggedErrorCode = 0
        lastDeniedAt = nil
        onPermissionStatusChange?(.ok)

        let rawState = descriptor.atIndex(1)?.stringValue?.lowercased() ?? "stopped"
        let state = PlaybackState(rawValue: rawState) ?? .stopped

        if state == .stopped {
            let track = SpotifyTrack(
                state: .stopped,
                title: "",
                artist: "",
                album: "",
                artURL: "",
                artID: "",
                isAppRunning: true
            )
            applyTrack(track)
            return
        }

        let title = descriptor.atIndex(2)?.stringValue ?? ""
        let artist = descriptor.atIndex(3)?.stringValue ?? ""
        let album = descriptor.atIndex(4)?.stringValue ?? ""
        let rawArtURL = descriptor.atIndex(5)?.stringValue ?? ""
        let normalizedURL = CoverProcessor.normalizeURL(rawArtURL)
        let artID = CoverProcessor.coverID(for: normalizedURL)

        let track = SpotifyTrack(
            state: state,
            title: title,
            artist: artist,
            album: album,
            artURL: normalizedURL,
            artID: artID,
            isAppRunning: true
        )
        applyTrack(track)
    }

    /// Dispatches a gadget media button (`prev`, `toggle`, `next`) to Spotify.
    public func sendCommand(_ command: MediaCommand) {
        guard isSpotifyRunning else {
            Log.shared.info("botão: \(command.rawValue) (Spotify fechado)", category: "spotify")
            return
        }

        guard isAuthorized else {
            Log.shared.warning("botão: \(command.rawValue) (sem permissão de Automação)", category: "spotify")
            checkAutomationPermissionAsync(askUser: true)
            return
        }

        Log.shared.info("botão: \(command.rawValue)", category: "spotify")

        let script: NSAppleScript?
        switch command {
        case .prev: script = prevScript
        case .toggle: script = toggleScript
        case .next: script = nextScript
        }

        var errorDict: NSDictionary?
        script?.executeAndReturnError(&errorDict)
        if let errorDict {
            let code = (errorDict[NSAppleScript.errorNumber] as? Int) ?? 0
            if code == Self.automationDeniedError {
                isAuthorized = false
                lastDeniedAt = Date()
                onPermissionStatusChange?(.denied)
                Log.shared.warning("spotify: sem permissão de Automação (-1743)", category: "spotify")
            }
            return
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(300)) { [weak self] in
            self?.refresh(forcePermissionRetry: false)
        }
    }

    private func applyTrack(_ track: SpotifyTrack) {
        let line = track.protocolLine
        let changed = (line != lastLineSent) || (track.artURL != currentTrack.artURL) || (track.isAppRunning != currentTrack.isAppRunning)
        currentTrack = track
        lastProtocolLine = line

        if changed {
            if line != lastLineSent {
                lastLineSent = line
                Log.shared.info("spotify: \(track.state.rawValue) | \(track.title) - \(track.artist)", category: "spotify")
            }
            onTrackChange?(track, line)
        }
    }
}
