import AppKit
import Foundation
import SQLite3

public struct ParsedNotification: Equatable {
    public let uuid: Data
    public let time: String
    public let bundleID: String
    public let appName: String
    public let title: String
    public let body: String

    public var protocolLine: String {
        Messages.notification(time: time, app: appName, title: title, body: body)
    }
}

/// Watches the macOS Notification Center SQLite database (`usernoted`) in read-only WAL mode.
public final class NotificationMonitor {
    public static let defaultDBPath: String = {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Group Containers/group.com.apple.usernoted/db2/db")
            .path
    }()

    public static let expectedSchemaVersion = 19
    private static let maxSeenUUIDs = 500
    private static let pollIntervalSeconds: TimeInterval = 1.0
    private static let deniedRetryIntervalSeconds: TimeInterval = 30.0
    private static let ownBundleID = "com.lumedesk.mac"

    private let dbPath: String
    private let settings: Settings
    private let timeZone: TimeZone
    private let resolveAppName: (String) -> String

    private let queue = DispatchQueue(label: "com.lumedesk.mac.notifications", qos: .utility)
    private var db: OpaquePointer?
    private var timer: DispatchSourceTimer?
    private var walSource: DispatchSourceFileSystemObject?
    private var walFD: Int32 = -1

    private var isRunning = false
    private var isSeeded = false
    private var isDisabledBySchemaError = false
    private var detectedVersion: Int?
    private var lastPermissionDeniedAt: Date?

    private var seenOrder: [Data] = []
    private var seenSet: Set<Data> = []
    private var appNameCache: [String: String] = [:]

    /// Invoked on the main thread when a new notification is discovered.
    public var onNotification: ((ParsedNotification) -> Void)?
    /// Invoked on the main thread when Full Disk Access or schema status changes.
    public var onStatusChange: ((PermissionStatus) -> Void)?

    public init(
        dbPath: String = NotificationMonitor.defaultDBPath,
        settings: Settings = .shared,
        timeZone: TimeZone = .current,
        appNameResolver: ((String) -> String)? = nil
    ) {
        self.dbPath = dbPath
        self.settings = settings
        self.timeZone = timeZone
        self.resolveAppName = appNameResolver ?? Self.defaultAppNameResolver
    }

    deinit {
        stop()
    }

    public func start() {
        queue.async { [weak self] in
            guard let self, !self.isRunning else { return }
            self.isRunning = true
            self.pollOnce(forcePermissionRetry: true)
            self.startWALWatcher()
            self.startTimer()
        }
    }

    public func stop() {
        queue.sync {
            isRunning = false
            timer?.cancel()
            timer = nil
            stopWALWatcher()
            closeDB()
        }
    }

    public func recheckPermission() {
        queue.async { [weak self] in
            guard let self, self.isRunning else { return }
            self.isDisabledBySchemaError = false
            self.lastPermissionDeniedAt = nil
            self.pollOnce(forcePermissionRetry: true)
        }
    }

    /// Synchronous single-step poll intended for unit tests.
    @discardableResult
    public func pollSynchronously() -> [ParsedNotification] {
        queue.sync {
            performPoll(forcePermissionRetry: true, deliverCallbacks: false)
        }
    }

    private func startTimer() {
        timer?.cancel()
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + Self.pollIntervalSeconds, repeating: Self.pollIntervalSeconds)
        t.setEventHandler { [weak self] in
            self?.pollOnce(forcePermissionRetry: false)
        }
        t.resume()
        timer = t
    }

    private func startWALWatcher() {
        stopWALWatcher()
        let walPath = dbPath + "-wal"
        let fd = Darwin.open(walPath, O_EVTONLY)
        guard fd >= 0 else { return }
        walFD = fd
        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .extend, .rename, .delete],
            queue: queue
        )
        src.setEventHandler { [weak self] in
            guard let self, self.isRunning else { return }
            let flags = src.data
            if flags.contains(.delete) || flags.contains(.rename) {
                self.stopWALWatcher()
            }
            self.pollOnce(forcePermissionRetry: false)
        }
        src.setCancelHandler { [fd] in
            Darwin.close(fd)
        }
        src.resume()
        walSource = src
    }

    private func stopWALWatcher() {
        if let src = walSource {
            walSource = nil
            walFD = -1
            src.cancel()
        } else if walFD >= 0 {
            Darwin.close(walFD)
            walFD = -1
        }
    }

    private func pollOnce(forcePermissionRetry: Bool) {
        _ = performPoll(forcePermissionRetry: forcePermissionRetry, deliverCallbacks: true)
        if walSource == nil && db != nil {
            startWALWatcher()
        }
    }

    private func performPoll(forcePermissionRetry: Bool, deliverCallbacks: Bool) -> [ParsedNotification] {
        guard !isDisabledBySchemaError else { return [] }

        if !forcePermissionRetry, let deniedAt = lastPermissionDeniedAt,
           Date().timeIntervalSince(deniedAt) < Self.deniedRetryIntervalSeconds {
            return []
        }

        if db == nil {
            guard openDB() else { return [] }
        }

        if !isSeeded {
            guard seedExistingUUIDs() else {
                closeDB()
                return []
            }
            isSeeded = true
            Log.shared.info("notificações: banco aberto (\(seenSet.count) existentes ignoradas)", category: "notifications")
            notifyStatus(.ok)
            return []
        }

        let fetched = fetchNewNotifications()
        switch fetched {
        case .success(let items):
            notifyStatus(.ok)
            if deliverCallbacks {
                for item in items {
                    Log.shared.info("notificação: \(item.appName) | \(item.title)", category: "notifications")
                    DispatchQueue.main.async { [weak self] in
                        self?.onNotification?(item)
                    }
                }
            }
            return items
        case .permissionDenied:
            closeDB()
            lastPermissionDeniedAt = Date()
            notifyStatus(.denied)
            return []
        case .schemaError:
            closeDB()
            isDisabledBySchemaError = true
            let verText = detectedVersion.map(String.init) ?? "?"
            Log.shared.error("notificações: formato do banco desconhecido (versão \(verText))", category: "notifications")
            notifyStatus(.error("formato do banco desconhecido (versão \(verText))"))
            return []
        case .transientError(let msg):
            Log.shared.warning("notificações: erro lendo banco (\(msg)); reabrindo na próxima rodada", category: "notifications")
            closeDB()
            return []
        }
    }

    private func openDB() -> Bool {
        var handle: OpaquePointer?
        let rc = sqlite3_open_v2(dbPath, &handle, SQLITE_OPEN_READONLY, nil)
        if rc != SQLITE_OK {
            let errMsg = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "rc=\(rc)"
            if let handle { sqlite3_close(handle) }
            Log.shared.warning("notificações: erro ao abrir banco (rc=\(rc): \(errMsg))", category: "notifications")
            if rc == SQLITE_CANTOPEN || rc == SQLITE_AUTH || rc == SQLITE_PERM {
                lastPermissionDeniedAt = Date()
                notifyStatus(.denied)
            }
            return false
        }
        db = handle
        sqlite3_busy_timeout(handle, 500)
        checkSchemaVersion()
        return true
    }

    private func closeDB() {
        if let handle = db {
            sqlite3_close(handle)
            db = nil
        }
    }

    private func checkSchemaVersion() {
        guard let db else { return }
        var stmt: OpaquePointer?
        let sql = "SELECT value FROM dbinfo WHERE key = 'version' LIMIT 1"
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            defer { sqlite3_finalize(stmt) }
            if sqlite3_step(stmt) == SQLITE_ROW, let cStr = sqlite3_column_text(stmt, 0) {
                let raw = String(cString: cStr)
                if let ver = Int(raw) {
                    detectedVersion = ver
                    if ver != Self.expectedSchemaVersion {
                        Log.shared.warning("notificações: versão do banco usernoted é \(ver) (esperada \(Self.expectedSchemaVersion)); tentando assim mesmo", category: "notifications")
                    }
                }
            }
        }
    }

    private func seedExistingUUIDs() -> Bool {
        guard let db else { return false }
        var stmt: OpaquePointer?
        let sql = "SELECT uuid FROM record ORDER BY rec_id DESC LIMIT 500"
        let rc = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        if rc != SQLITE_OK {
            handlePrepareFailure(rc: rc)
            return false
        }
        defer { sqlite3_finalize(stmt) }

        var initial: [Data] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let uuid = readBlob(stmt: stmt, column: 0) {
                initial.append(uuid)
            }
        }
        for uuid in initial.reversed() {
            markSeen(uuid)
        }
        return true
    }

    private enum FetchResult {
        case success([ParsedNotification])
        case permissionDenied
        case schemaError
        case transientError(String)
    }

    private func fetchNewNotifications() -> FetchResult {
        guard let db else { return .transientError("banco fechado") }
        var stmt: OpaquePointer?
        let sql = """
            SELECT r.uuid, r.data, r.delivered_date, a.identifier
            FROM record r LEFT JOIN app a ON a.app_id = r.app_id
            ORDER BY r.rec_id DESC LIMIT 50
            """
        let rc = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        if rc != SQLITE_OK {
            if rc == SQLITE_CANTOPEN || rc == SQLITE_AUTH || rc == SQLITE_PERM {
                return .permissionDenied
            }
            if rc == SQLITE_ERROR {
                return .schemaError
            }
            return .transientError(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }

        struct RawRow {
            let uuid: Data
            let data: Data
            let deliveredDate: Double?
            let appIdentifier: String?
        }

        var unseenRows: [RawRow] = []
        while true {
            let stepRC = sqlite3_step(stmt)
            if stepRC == SQLITE_ROW {
                guard let uuid = readBlob(stmt: stmt, column: 0),
                      let plistData = readBlob(stmt: stmt, column: 1) else {
                    continue
                }
                if seenSet.contains(uuid) {
                    continue
                }
                let delivered: Double? = (sqlite3_column_type(stmt, 2) == SQLITE_NULL)
                    ? nil
                    : sqlite3_column_double(stmt, 2)
                let ident: String? = sqlite3_column_text(stmt, 3).map { String(cString: $0) }
                unseenRows.append(RawRow(uuid: uuid, data: plistData, deliveredDate: delivered, appIdentifier: ident))
            } else if stepRC == SQLITE_DONE {
                break
            } else if stepRC == SQLITE_CANTOPEN || stepRC == SQLITE_AUTH || stepRC == SQLITE_PERM {
                return .permissionDenied
            } else {
                return .transientError(String(cString: sqlite3_errmsg(db)))
            }
        }

        let ignored = settings.ignoredNotificationBundles
        var results: [ParsedNotification] = []
        for row in unseenRows.reversed() {
            markSeen(row.uuid)
            guard let parsed = decodeNotification(
                uuid: row.uuid,
                plistData: row.data,
                deliveredDate: row.deliveredDate,
                fallbackBundleID: row.appIdentifier
            ) else {
                continue
            }
            if parsed.bundleID == Self.ownBundleID || ignored.contains(parsed.bundleID) {
                continue
            }
            results.append(parsed)
        }
        return .success(results)
    }

    private func handlePrepareFailure(rc: Int32) {
        if rc == SQLITE_CANTOPEN || rc == SQLITE_AUTH || rc == SQLITE_PERM {
            lastPermissionDeniedAt = Date()
            notifyStatus(.denied)
        } else if rc == SQLITE_ERROR {
            isDisabledBySchemaError = true
            let verText = detectedVersion.map(String.init) ?? "?"
            Log.shared.error("notificações: formato do banco desconhecido (versão \(verText))", category: "notifications")
            notifyStatus(.error("formato do banco desconhecido (versão \(verText))"))
        }
    }

    private func decodeNotification(
        uuid: Data,
        plistData: Data,
        deliveredDate: Double?,
        fallbackBundleID: String?
    ) -> ParsedNotification? {
        guard let obj = try? PropertyListSerialization.propertyList(from: plistData, options: [], format: nil),
              let dict = obj as? [String: Any] else {
            return nil
        }

        let bundleID = (dict["app"] as? String) ?? fallbackBundleID ?? ""
        let appName = cachedAppName(for: bundleID)

        let req = dict["req"] as? [String: Any] ?? [:]
        let rawTitle = (req["titl"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let rawSubt = (req["subt"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let rawBody = (req["body"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        let title = rawTitle.isEmpty ? appName : rawTitle
        let body: String
        if !rawSubt.isEmpty && !rawBody.isEmpty {
            body = "\(rawSubt) — \(rawBody)"
        } else if !rawSubt.isEmpty {
            body = rawSubt
        } else {
            body = rawBody
        }

        let date: Date
        if let deliveredDate, deliveredDate > 0 {
            date = Date(timeIntervalSinceReferenceDate: deliveredDate)
        } else if let plistDate = dict["date"] as? Date {
            date = plistDate
        } else if let plistNum = dict["date"] as? Double, plistNum > 0 {
            date = Date(timeIntervalSinceReferenceDate: plistNum)
        } else {
            date = Date()
        }

        let hhmm = Clock.hhmm(for: date, timeZone: timeZone)
        return ParsedNotification(
            uuid: uuid,
            time: hhmm,
            bundleID: bundleID,
            appName: appName,
            title: title,
            body: body
        )
    }

    private func cachedAppName(for bundleID: String) -> String {
        guard !bundleID.isEmpty else { return "macOS" }
        if let cached = appNameCache[bundleID] {
            return cached
        }
        let resolved = resolveAppName(bundleID)
        appNameCache[bundleID] = resolved
        return resolved
    }

    private static func defaultAppNameResolver(_ bundleID: String) -> String {
        guard !bundleID.isEmpty else { return "macOS" }
        if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            var name = FileManager.default.displayName(atPath: appURL.path)
            if name.hasSuffix(".app") {
                name = String(name.dropLast(4))
            }
            if !name.isEmpty {
                return name
            }
        }
        return bundleID
    }

    private func markSeen(_ uuid: Data) {
        guard !seenSet.contains(uuid) else { return }
        seenSet.insert(uuid)
        seenOrder.append(uuid)
        while seenOrder.count > Self.maxSeenUUIDs {
            let oldest = seenOrder.removeFirst()
            seenSet.remove(oldest)
        }
    }

    private func readBlob(stmt: OpaquePointer?, column: Int32) -> Data? {
        guard let bytes = sqlite3_column_blob(stmt, column) else { return nil }
        let count = Int(sqlite3_column_bytes(stmt, column))
        guard count > 0 else { return nil }
        return Data(bytes: bytes, count: count)
    }

    private func notifyStatus(_ status: PermissionStatus) {
        DispatchQueue.main.async { [weak self] in
            self?.onStatusChange?(status)
        }
    }
}
