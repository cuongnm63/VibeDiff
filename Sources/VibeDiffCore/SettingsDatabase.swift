import Foundation
import SQLite3

/// The app's settings in one SQLite file: a row for each key, with the value as an XML property list. All of them are in memory too.
public final class SettingsDatabase {
    private let handle: OpaquePointer
    private var values: [String: Any] = [:]
    /// The file was made by this `init`.
    public private(set) var isNew = false

    /// A file that is no database any more is moved aside, and a new one begun.
    public init(at url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        do {
            handle = try Self.open(url)
        } catch let error as Failure where [SQLITE_NOTADB, SQLITE_CORRUPT].contains(error.code) {
            let aside = url.path + ".damaged-\(Int(Date.now.timeIntervalSince1970))"
            try FileManager.default.moveItem(atPath: url.path, toPath: aside)
            for end in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + end) }
            handle = try Self.open(url)
        }
        isNew = try version() == 0
        try run("CREATE TABLE IF NOT EXISTS settings (key TEXT PRIMARY KEY NOT NULL, value TEXT NOT NULL) WITHOUT ROWID")
        if isNew { try run("PRAGMA user_version = 1") }
        try load()
    }

    deinit { sqlite3_close_v2(handle) }

    private struct Failure: Error { let code: Int32, message: String }

    private static func open(_ url: URL) throws -> OpaquePointer {
        var opened: OpaquePointer?
        let code = sqlite3_open_v2(url.path, &opened, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
        guard code == SQLITE_OK, let opened else {
            sqlite3_close_v2(opened)
            throw Failure(code: code, message: "The settings could not be opened.")
        }
        sqlite3_busy_timeout(opened, 1000)
        // A window that is dragged writes many times a second; this way no write waits for the disk. It also finds a damaged file.
        let checked = sqlite3_exec(opened, "PRAGMA journal_mode = WAL; PRAGMA synchronous = NORMAL; SELECT count(*) FROM sqlite_master", nil, nil, nil)
        guard checked == SQLITE_OK else {
            sqlite3_close_v2(opened)
            throw Failure(code: checked, message: "The settings could not be read.")
        }
        return opened
    }

    @discardableResult
    private func run(_ sql: String, _ arguments: [String] = [], row: (OpaquePointer) -> Void = { _ in }) throws -> Int32 {
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw failure }
        for (index, argument) in arguments.enumerated() {
            // SQLITE_TRANSIENT: SQLite makes its own copy.
            sqlite3_bind_text(statement, Int32(index + 1), argument, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        }
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: row(statement)
            case SQLITE_DONE: return sqlite3_changes(handle)
            default: throw failure
            }
        }
    }

    private var failure: Failure { Failure(code: sqlite3_errcode(handle), message: String(cString: sqlite3_errmsg(handle))) }

    private func version() throws -> Int32 {
        var version: Int32 = 0
        try run("PRAGMA user_version") { version = sqlite3_column_int($0, 0) }
        return version
    }

    private func load() throws {
        try run("SELECT key, value FROM settings") { row in
            guard let key = sqlite3_column_text(row, 0), let text = sqlite3_column_text(row, 1) else { return }
            values[String(cString: key)] = try? PropertyListSerialization.propertyList(from: Data(String(cString: text).utf8), format: nil)
        }
    }

    public func read(_ key: String) -> Any? { values[key] }

    /// nil removes it. A value that cannot be written to the disk is still kept until the app ends.
    public func write(_ value: Any?, _ key: String) {
        guard let value else {
            if values.removeValue(forKey: key) != nil { _ = try? run("DELETE FROM settings WHERE key = ?", [key]) }
            return
        }
        if let known = values[key], (known as AnyObject).isEqual(value) { return }
        guard let data = try? PropertyListSerialization.data(fromPropertyList: value, format: .xml, options: 0) else { return }
        values[key] = value
        _ = try? run("INSERT INTO settings (key, value) VALUES (?, ?) ON CONFLICT (key) DO UPDATE SET value = excluded.value", [key, String(decoding: data, as: UTF8.self)])
    }
}
