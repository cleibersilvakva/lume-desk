import Foundation
import SQLite3
import Testing
@testable import LumeDesk

@Suite("Notifications Tests")
struct NotificationsTests {

    private func makeTestDB() throws -> (path: String, db: OpaquePointer) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lumedesk-notif-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dbPath = dir.appendingPathComponent("db").path

        var db: OpaquePointer?
        #expect(sqlite3_open(dbPath, &db) == SQLITE_OK)
        guard let handle = db else {
            throw NSError(domain: "NotificationsTests", code: 1)
        }

        let schema = """
            PRAGMA journal_mode=WAL;
            CREATE TABLE dbinfo (key VARCHAR, value VARCHAR);
            INSERT INTO dbinfo (key, value) VALUES ('version', '19');
            CREATE TABLE app (app_id INTEGER PRIMARY KEY, identifier VARCHAR, badge INTEGER NULL);
            CREATE TABLE record (
                rec_id INTEGER PRIMARY KEY,
                app_id INTEGER,
                uuid BLOB,
                data BLOB,
                request_date REAL,
                request_last_date REAL,
                delivered_date REAL,
                presented BOOLEAN,
                style INTEGER,
                snooze_fire_date REAL
            );
            """
        #expect(sqlite3_exec(handle, schema, nil, nil, nil) == SQLITE_OK)
        return (dbPath, handle)
    }

    private func insertApp(db: OpaquePointer, id: Int32, identifier: String) {
        var stmt: OpaquePointer?
        #expect(sqlite3_prepare_v2(db, "INSERT INTO app (app_id, identifier) VALUES (?, ?)", -1, &stmt, nil) == SQLITE_OK)
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int(stmt, 1, id)
        sqlite3_bind_text(stmt, 2, (identifier as NSString).utf8String, -1, nil)
        #expect(sqlite3_step(stmt) == SQLITE_DONE)
    }

    private func insertRecord(
        db: OpaquePointer,
        recID: Int32,
        appID: Int32,
        uuid: Data,
        bundleID: String,
        date: Date,
        title: String?,
        subtitle: String?,
        body: String?
    ) throws {
        var req: [String: Any] = [:]
        if let title { req["titl"] = title }
        if let subtitle { req["subt"] = subtitle }
        if let body { req["body"] = body }

        let plist: [String: Any] = [
            "app": bundleID,
            "date": date.timeIntervalSinceReferenceDate,
            "req": req
        ]
        let bplist = try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)

        var stmt: OpaquePointer?
        let sql = "INSERT INTO record (rec_id, app_id, uuid, data, delivered_date) VALUES (?, ?, ?, ?, ?)"
        #expect(sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK)
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_int(stmt, 1, recID)
        sqlite3_bind_int(stmt, 2, appID)
        _ = uuid.withUnsafeBytes { ptr in
            sqlite3_bind_blob(stmt, 3, ptr.baseAddress, Int32(uuid.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        }
        _ = bplist.withUnsafeBytes { ptr in
            sqlite3_bind_blob(stmt, 4, ptr.baseAddress, Int32(bplist.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        }
        sqlite3_bind_double(stmt, 5, date.timeIntervalSinceReferenceDate)
        #expect(sqlite3_step(stmt) == SQLITE_DONE)
    }

    @Test("Seeds existing records without resending, formats N line, ignores focus, and handles reused rec_id")
    func notificationsEndToEnd() throws {
        let (dbPath, db) = try makeTestDB()
        defer {
            sqlite3_close(db)
            try? FileManager.default.removeItem(at: URL(fileURLWithPath: dbPath).deletingLastPathComponent())
        }

        let tz = TimeZone(identifier: "America/Sao_Paulo")!
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let ts = cal.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 19, minute: 20))!

        insertApp(db: db, id: 1, identifier: "com.apple.MobileSMS")
        insertApp(db: db, id: 2, identifier: "com.apple.controlcenter.notifications.focus")
        insertApp(db: db, id: 3, identifier: "com.lumedesk.mac")

        // Pre-existing record (must NOT be sent on startup)
        try insertRecord(
            db: db,
            recID: 10,
            appID: 1,
            uuid: Data([0x01, 0x02, 0x03, 0x04]),
            bundleID: "com.apple.MobileSMS",
            date: ts,
            title: "Antiga",
            subtitle: nil,
            body: "Não deve reenviar"
        )

        let suite = UserDefaults(suiteName: "com.lumedesk.test.\(UUID().uuidString)")!
        let settings = Settings(defaults: suite)
        let monitor = NotificationMonitor(
            dbPath: dbPath,
            settings: settings,
            timeZone: tz,
            appNameResolver: { id in
                id == "com.apple.MobileSMS" ? "Mensagens" : id
            }
        )
        defer { monitor.stop() }

        // First poll seeds existing UUIDs and emits nothing
        let first = monitor.pollSynchronously()
        #expect(first.isEmpty)

        // Insert a real notification + ignored focus + own app notification
        try insertRecord(
            db: db,
            recID: 11,
            appID: 1,
            uuid: Data([0xAA, 0xBB, 0xCC, 0xDD]),
            bundleID: "com.apple.MobileSMS",
            date: ts,
            title: "Ana",
            subtitle: "Grupo",
            body: "Chego às 8"
        )
        try insertRecord(
            db: db,
            recID: 12,
            appID: 2,
            uuid: Data([0x02, 0x02, 0x02, 0x02]),
            bundleID: "com.apple.controlcenter.notifications.focus",
            date: ts,
            title: "Foco",
            subtitle: nil,
            body: "Não Perturbe"
        )
        try insertRecord(
            db: db,
            recID: 13,
            appID: 3,
            uuid: Data([0x03, 0x03, 0x03, 0x03]),
            bundleID: "com.lumedesk.mac",
            date: ts,
            title: "Self",
            subtitle: nil,
            body: "Ignorar"
        )

        let second = monitor.pollSynchronously()
        #expect(second.count == 1)
        #expect(second[0].protocolLine == "N\t19:20\tMensagens\tAna\tGrupo — Chego às 8")

        // Delete rec_id 11..13 and reuse rec_id = 11 with a brand new UUID (tests UUID tracking vs rec_id)
        #expect(sqlite3_exec(db, "DELETE FROM record WHERE rec_id >= 11;", nil, nil, nil) == SQLITE_OK)
        try insertRecord(
            db: db,
            recID: 11,
            appID: 1,
            uuid: Data([0xFE, 0xED, 0xFA, 0xCE]),
            bundleID: "com.apple.MobileSMS",
            date: ts,
            title: "",
            subtitle: nil,
            body: "Chego às 8 — ok?"
        )

        let third = monitor.pollSynchronously()
        #expect(third.count == 1)
        // Empty title falls back to appName ("Mensagens")
        #expect(third[0].protocolLine == "N\t19:20\tMensagens\tMensagens\tChego às 8 — ok?")
    }
}
