import Foundation
import os

public final class Log {
    public static let shared = Log()

    public static let logDirectoryURL: URL = {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/LumeDesk", isDirectory: true)
    }()

    public static let logFileURL: URL = {
        logDirectoryURL.appendingPathComponent("lume-desk.log", isDirectory: false)
    }()

    private static let maxFileSize: UInt64 = 5 * 1024 * 1024

    public var logToStdout: Bool = false

    private let queue = DispatchQueue(label: "com.lumedesk.mac.log", qos: .utility)
    private let loggers: [String: Logger] = [
        "app": Logger(subsystem: "com.lumedesk.mac", category: "app"),
        "serial": Logger(subsystem: "com.lumedesk.mac", category: "serial"),
        "ble": Logger(subsystem: "com.lumedesk.mac", category: "ble"),
        "spotify": Logger(subsystem: "com.lumedesk.mac", category: "spotify"),
        "weather": Logger(subsystem: "com.lumedesk.mac", category: "weather"),
        "notifications": Logger(subsystem: "com.lumedesk.mac", category: "notifications"),
        "gadget": Logger(subsystem: "com.lumedesk.mac", category: "gadget")
    ]
    private let timeFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss"
        df.locale = Locale(identifier: "en_US_POSIX")
        return df
    }()

    private init() {}

    public func info(_ message: String, category: String = "app") {
        let logger = loggers[category] ?? loggers["app"]!
        logger.info("\(message, privacy: .public)")
        writeLine(message)
    }

    public func warning(_ message: String, category: String = "app") {
        let logger = loggers[category] ?? loggers["app"]!
        logger.warning("\(message, privacy: .public)")
        writeLine(message)
    }

    public func error(_ message: String, category: String = "app") {
        let logger = loggers[category] ?? loggers["app"]!
        logger.error("\(message, privacy: .public)")
        writeLine(message)
    }

    private func writeLine(_ message: String) {
        let toStdout = logToStdout
        queue.async { [weak self] in
            guard let self else { return }
            let stamp = self.timeFormatter.string(from: Date())
            let line = "\(stamp) \(message)\n"
            if toStdout {
                fputs(line, stdout)
                fflush(stdout)
            }
            self.appendToFile(line)
        }
    }

    private func appendToFile(_ line: String) {
        let fm = FileManager.default
        let dir = Self.logDirectoryURL
        let file = Self.logFileURL

        do {
            if !fm.fileExists(atPath: dir.path) {
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            }
            if let attrs = try? fm.attributesOfItem(atPath: file.path),
               let size = attrs[.size] as? UInt64,
               size > Self.maxFileSize {
                let backup = dir.appendingPathComponent("lume-desk.log.1", isDirectory: false)
                try? fm.removeItem(at: backup)
                try? fm.moveItem(at: file, to: backup)
            }
            guard let data = line.data(using: .utf8) else { return }
            if fm.fileExists(atPath: file.path) {
                let handle = try FileHandle(forWritingTo: file)
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: data)
            } else {
                try data.write(to: file, options: .atomic)
            }
        } catch {
            // Avoid infinite recursion if log directory is not writable (e.g. during sandboxed tests).
        }
    }
}
