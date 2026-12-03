import Foundation

public enum PlaybackState: String, Equatable {
    case playing
    case paused
    case stopped
}

public enum MediaCommand: String, Equatable {
    case prev
    case toggle
    case next
}

public enum IncomingMessage: Equatable {
    case mediaCommand(MediaCommand)
    case artRequest(id: String, offset: Int)
    case corruptedControl(raw: String)
    case deviceLog(String)
    case ignored
}

public enum Messages {
    /// Validates a firmware-compatible cover ID: either empty or 10 lowercase hex digits.
    public static func isValidArtId(_ id: String) -> Bool {
        if id.isEmpty { return true }
        guard id.utf8.count == 10 else { return false }
        for b in id.utf8 {
            let isDigit = b >= 0x30 && b <= 0x39
            let isLowerHex = b >= 0x61 && b <= 0x66
            if !isDigit && !isLowerHex { return false }
        }
        return true
    }

    public static func stats(cpu: Int, ram: Int, disk: Int) -> String {
        let c = min(100, max(0, cpu))
        let r = min(100, max(0, ram))
        let d = min(100, max(0, disk))
        return "S\t\(c)\t\(r)\t\(d)"
    }

    public static func clock(time: String, date: String, days: String) -> String {
        "T\t\(clean(time, limit: 16))\t\(clean(date, limit: 40))\t\(clean(days, limit: 64))"
    }

    public static func music(
        state: PlaybackState,
        title: String,
        artist: String,
        album: String,
        artId: String
    ) -> String {
        let safeTitle = clean(title, limit: 100)
        let safeArtist = clean(artist, limit: 80).uppercased()
        let safeAlbum = clean(album, limit: 80)
        let safeArtId = isValidArtId(artId) ? artId : ""
        return "M\t\(state.rawValue)\t\(safeTitle)\t\(safeArtist)\t\(safeAlbum)\t\(safeArtId)"
    }

    public static var stoppedMusic: String {
        "M\tstopped\t\t\t\t"
    }

    public static func notification(time: String, app: String, title: String, body: String) -> String {
        let safeTime = clean(time, limit: 16)
        let safeApp = clean(app, limit: 40)
        let safeTitle = clean(title, limit: 120)
        let safeBody = clean(body, limit: 220)
        return "N\t\(safeTime)\t\(safeApp)\t\(safeTitle)\t\(safeBody)"
    }

    public static func weather(
        city: String,
        temp: Int,
        kind: String,
        condition: String,
        detail: String
    ) -> String {
        let safeCity = clean(city, limit: 40).uppercased()
        let safeKind = clean(kind, limit: 24)
        let safeCondition = clean(condition, limit: 60)
        let safeDetail = clean(detail, limit: 120)
        return "W\t\(safeCity)\t\(temp)°\t\(safeKind)\t\(safeCondition)\t\(safeDetail)"
    }

    public static func hourly(index: Int, hour: Int, kind: String, temp: Int) -> String {
        let safeKind = clean(kind, limit: 24)
        return "H\t\(index)\t\(hour)h\t\(safeKind)\t\(temp)°"
    }

    public static func artChunk(id: String, offset: Int, base64: String) -> String {
        "A\t\(id)\t\(offset)\t\(base64)"
    }

    public static func page(_ index: Int) -> String {
        let clamped = ((index % 3) + 3) % 3
        return "P\t\(clamped)"
    }

    public static func snapshot() -> String {
        "X"
    }

    private static let errorLogNeedles = ["Guru", "Backtrace", "rst:0x", "abort()"]

    /// Parses a trimmed line received from the gadget over USB or BLE.
    public static func parseIncoming(_ line: String) -> IncomingMessage {
        guard !line.isEmpty else { return .ignored }

        if let body = LineCodec.decode(line) {
            if body.hasPrefix("C\t") {
                let cmdRaw = String(body.dropFirst(2))
                if let cmd = MediaCommand(rawValue: cmdRaw) {
                    return .mediaCommand(cmd)
                }
                return .ignored
            }
            if body.hasPrefix("R\t") {
                let parts = body.split(separator: "\t", omittingEmptySubsequences: false)
                guard parts.count >= 2 else { return .ignored }
                let artId = String(parts[1])
                let offset: Int
                if parts.count >= 3, let parsed = Int(parts[2]), parsed >= 0 {
                    offset = parsed
                } else {
                    offset = 0
                }
                return .artRequest(id: artId, offset: offset)
            }
            return .ignored
        }

        if line.hasPrefix("C\t") || line.hasPrefix("R\t") {
            return .corruptedControl(raw: String(line.prefix(80)))
        }

        if line.hasPrefix("E (") || line.hasPrefix("W (")
            || errorLogNeedles.contains(where: { line.contains($0) }) {
            return .deviceLog(String(line.prefix(200)))
        }

        return .ignored
    }
}
