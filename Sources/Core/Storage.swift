import Foundation
import Security
import SQLite3

struct StorageError: Error, Equatable {
    let code: Int32
}

enum SecureStorage {
    private static let service = "com.senorkotek.mlem-network-inspector.proxy"

    private static func query(_ id: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: id.uuidString,
         kSecAttrSynchronizable as String: false]
    }

    static func read(_ id: UUID) throws -> Credentials? {
        var query = query(id)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else { throw StorageError(code: status) }
        return try JSONDecoder().decode(Credentials.self, from: data)
    }

    static func set(_ credentials: Credentials?, for id: UUID) throws {
        let query = query(id)
        guard let credentials else {
            let code = SecItemDelete(query as CFDictionary)
            guard code == errSecSuccess || code == errSecItemNotFound else { throw StorageError(code: code) }
            return
        }
        let data = try JSONEncoder().encode(credentials)
        var code = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if code == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            code = SecItemAdd(item as CFDictionary, nil)
        }
        guard code == errSecSuccess else { throw StorageError(code: code) }
    }
}

private final class Database {
    let handle: OpaquePointer

    init(url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        var db: OpaquePointer?
        let code = sqlite3_open_v2(url.path, &db, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil)
        guard code == SQLITE_OK, let db else {
            if let db { sqlite3_close_v2(db) }
            throw StorageError(code: code)
        }
        handle = db
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        sqlite3_busy_timeout(handle, 3000)
        try execute("PRAGMA secure_delete=ON")
        try execute("PRAGMA foreign_keys=ON")
        try execute("""
            CREATE TABLE IF NOT EXISTS runs (
              id TEXT PRIMARY KEY, started REAL NOT NULL, profile TEXT NOT NULL, mode TEXT NOT NULL, baseline INTEGER NOT NULL, value BLOB NOT NULL
            );
            CREATE INDEX IF NOT EXISTS runs_date ON runs(started);
            CREATE INDEX IF NOT EXISTS runs_profile_date ON runs(profile, started);
            CREATE TABLE IF NOT EXISTS run_services (run_id TEXT NOT NULL, service_id TEXT NOT NULL, PRIMARY KEY(run_id, service_id), FOREIGN KEY(run_id) REFERENCES runs(id) ON DELETE CASCADE);
            CREATE INDEX IF NOT EXISTS run_services_service ON run_services(service_id, run_id);
            CREATE TABLE IF NOT EXISTS events (
              id TEXT PRIMARY KEY, date REAL NOT NULL, value BLOB NOT NULL
            );
            CREATE INDEX IF NOT EXISTS events_date ON events(date);
            """)
    }

    deinit { sqlite3_close_v2(handle) }

    func execute(_ sql: String) throws {
        let code = sqlite3_exec(handle, sql, nil, nil, nil)
        guard code == SQLITE_OK else { throw StorageError(code: code) }
    }

    func statement<T>(_ sql: String, _ execute: (OpaquePointer) throws -> T) throws -> T {
        var stmt: OpaquePointer?
        let code = sqlite3_prepare_v2(handle, sql, -1, &stmt, nil)
        guard code == SQLITE_OK, let stmt else { throw StorageError(code: code) }
        defer { sqlite3_finalize(stmt) }
        return try execute(stmt)
    }

    func step(_ statement: OpaquePointer) throws {
        let code = sqlite3_step(statement)
        guard code == SQLITE_DONE else { throw StorageError(code: code) }
    }
}

actor HistoryStorage {
    struct Filter: Sendable {
        var since = Date.distantPast
        var until = Date.distantFuture
        var profile: UUID?
        var service: UUID?
        var mode: TestMode?
        var baselineOnly = false
        var completeMeasurementsOnly = false
        var limit = 500
        var offset = 0
    }

    private let url: URL
    private var db: Database?
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init(url: URL) { self.url = url }

    private var database: Database {
        get throws {
            if let db { return db }
            let opened = try Database(url: url)
            db = opened
            return opened
        }
    }

    func save(_ run: Run) throws {
        let value = try encoder.encode(run)
        let db = try database
        try db.execute("BEGIN")
        do {
            try db.statement("INSERT INTO runs (id, started, profile, mode, baseline, value) VALUES (?, ?, ?, ?, ?, ?) ON CONFLICT(id) DO UPDATE SET baseline=excluded.baseline, value=excluded.value") { stmt in
                bind(run.id.uuidString, to: stmt, column: 1)
                sqlite3_bind_double(stmt, 2, run.started.timeIntervalSince1970)
                bind(run.profileID.uuidString, to: stmt, column: 3)
                bind(run.mode.rawValue, to: stmt, column: 4)
                sqlite3_bind_int(stmt, 5, run.baseline ? 1 : 0)
                bind(value, to: stmt, column: 6)
                try db.step(stmt)
            }
            try db.statement("INSERT OR IGNORE INTO run_services (run_id, service_id) VALUES (?, ?)") { stmt in
                for service in Set(run.probes.map(\.serviceID)) {
                    bind(run.id.uuidString, to: stmt, column: 1)
                    bind(service.uuidString, to: stmt, column: 2)
                    try db.step(stmt)
                    sqlite3_reset(stmt)
                }
            }
            try db.execute("COMMIT")
        } catch {
            try? db.execute("ROLLBACK")
            throw error
        }
    }

    func saveEvent(_ event: NetworkEvent) throws {
        let value = try encoder.encode(event)
        let db = try database
        try db.statement("INSERT OR REPLACE INTO events (id, date, value) VALUES (?, ?, ?)") { stmt in
            bind(event.id.uuidString, to: stmt, column: 1)
            sqlite3_bind_double(stmt, 2, event.date.timeIntervalSince1970)
            bind(value, to: stmt, column: 3)
            try db.step(stmt)
        }
    }

    func runs(_ filter: Filter = .init()) throws -> [Run] {
        try database.statement("""
            SELECT value FROM runs WHERE started >= ? AND started < ? AND (? IS NULL OR profile = ?)
            AND (? IS NULL OR EXISTS (SELECT 1 FROM run_services WHERE run_id = runs.id AND service_id = ?))
            AND (? IS NULL OR mode = ?) AND (? = 0 OR baseline = 1)
            AND (? = 0 OR (
                json_extract(CAST(value AS TEXT), '$.cancelled') = 0 AND
                ((mode = 'speed' AND json_type(CAST(value AS TEXT), '$.speed') = 'object')
                 OR EXISTS (SELECT 1 FROM run_services WHERE run_id = runs.id))
            ))
            ORDER BY started DESC, id LIMIT ? OFFSET ?
            """) { stmt in
                sqlite3_bind_double(stmt, 1, filter.since.timeIntervalSince1970)
                sqlite3_bind_double(stmt, 2, filter.until.timeIntervalSince1970)
                if let profile = filter.profile {
                    bind(profile.uuidString, to: stmt, column: 3)
                    bind(profile.uuidString, to: stmt, column: 4)
                }
                if let service = filter.service {
                    bind(service.uuidString, to: stmt, column: 5)
                    bind(service.uuidString, to: stmt, column: 6)
                }
                if let mode = filter.mode {
                    bind(mode.rawValue, to: stmt, column: 7)
                    bind(mode.rawValue, to: stmt, column: 8)
                }
                sqlite3_bind_int(stmt, 9, filter.baselineOnly ? 1 : 0)
                sqlite3_bind_int(stmt, 10, filter.completeMeasurementsOnly ? 1 : 0)
                sqlite3_bind_int64(stmt, 11, Int64(filter.limit))
                sqlite3_bind_int64(stmt, 12, Int64(filter.offset))
                return try rows(stmt, as: Run.self)
            }
    }

    func events(since: Date = .distantPast, until: Date = .distantFuture) throws -> [NetworkEvent] {
        try database.statement("SELECT value FROM events WHERE date >= ? AND date < ? ORDER BY date DESC LIMIT 1000") { stmt in
            sqlite3_bind_double(stmt, 1, since.timeIntervalSince1970)
            sqlite3_bind_double(stmt, 2, until.timeIntervalSince1970)
            return try rows(stmt, as: NetworkEvent.self)
        }
    }

    func delete(_ id: UUID) throws {
        let db = try database
        try db.statement("DELETE FROM runs WHERE id = ?") { stmt in
            bind(id.uuidString, to: stmt, column: 1)
            try db.step(stmt)
        }
    }

    func prune(before cutoff: Date) throws {
        let db = try database
        try db.execute("BEGIN")
        do {
            for sql in ["DELETE FROM runs WHERE started < ?", "DELETE FROM events WHERE date < ?"] {
                try db.statement(sql) { stmt in
                    sqlite3_bind_double(stmt, 1, cutoff.timeIntervalSince1970)
                    try db.step(stmt)
                }
            }
            try db.execute("COMMIT")
        } catch {
            try? db.execute("ROLLBACK")
            throw error
        }
    }

    func clear() throws {
        try prune(before: .distantFuture)
        try database.execute("VACUUM")
    }

    private func rows<T: Decodable>(_ stmt: OpaquePointer, as type: T.Type) throws -> [T] {
        var items: [T] = []
        var code = sqlite3_step(stmt)
        while code == SQLITE_ROW {
            guard let pointer = sqlite3_column_blob(stmt, 0) else { throw StorageError(code: SQLITE_CORRUPT) }
            let data = Data(bytes: pointer, count: Int(sqlite3_column_bytes(stmt, 0)))
            items.append(try decoder.decode(type, from: data))
            code = sqlite3_step(stmt)
        }
        guard code == SQLITE_DONE else { throw StorageError(code: code) }
        return items
    }

    private func bind(_ text: String, to stmt: OpaquePointer, column: Int32) {
        sqlite3_bind_text(stmt, column, text, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
    }

    private func bind(_ data: Data, to stmt: OpaquePointer, column: Int32) {
        _ = data.withUnsafeBytes {
            sqlite3_bind_blob(stmt, column, $0.baseAddress, Int32($0.count),
                unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        }
    }
}
