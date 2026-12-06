import Foundation
#if canImport(SQLite3)
import SQLite3
#else
import CSQLite
#endif

public enum SQLiteError: Error, LocalizedError, Equatable {
    case openFailed(String)
    case prepareFailed(message: String, sql: String)
    case stepFailed(message: String, sql: String)
    case bindFailed(message: String)

    public var errorDescription: String? {
        switch self {
        case .openFailed(let message): "Could not open the database: \(message)"
        case .prepareFailed(let message, let sql): "SQL prepare failed (\(message)): \(sql)"
        case .stepFailed(let message, let sql): "SQL execution failed (\(message)): \(sql)"
        case .bindFailed(let message): "SQL parameter binding failed: \(message)"
        }
    }
}

/// A value bound to, or read from, a SQLite statement.
public enum SQLiteValue: Hashable, Sendable {
    case null
    case integer(Int64)
    case real(Double)
    case text(String)
}

public extension SQLiteValue {
    init(_ value: String?) { self = value.map { .text($0) } ?? .null }
    init(_ value: Int) { self = .integer(Int64(value)) }
    init(_ value: Double) { self = .real(value) }
    init(_ value: Date) { self = .real(value.timeIntervalSince1970) }
    init(_ value: Date?) { self = value.map { .real($0.timeIntervalSince1970) } ?? .null }
    init(_ value: UUID?) { self = value.map { .text($0.uuidString) } ?? .null }
}

/// A result row, addressed by column name.
public struct SQLiteRow: Sendable {
    public let values: [String: SQLiteValue]

    public func string(_ column: String) -> String? {
        switch values[column] {
        case .text(let s): s
        case .integer(let i): String(i)
        case .real(let d): String(d)
        default: nil
        }
    }

    public func int(_ column: String) -> Int {
        switch values[column] {
        case .integer(let i): Int(i)
        case .real(let d): Int(d)
        case .text(let s): Int(s) ?? 0
        default: 0
        }
    }

    public func int64(_ column: String) -> Int64 {
        switch values[column] {
        case .integer(let i): i
        case .real(let d): Int64(d)
        default: 0
        }
    }

    public func double(_ column: String) -> Double? {
        switch values[column] {
        case .real(let d): d
        case .integer(let i): Double(i)
        default: nil
        }
    }

    public func date(_ column: String) -> Date? {
        double(column).map(Date.init(timeIntervalSince1970:))
    }

    public func uuid(_ column: String) -> UUID? {
        string(column).flatMap(UUID.init(uuidString:))
    }
}

/// A thin, thread-safe wrapper over one SQLite connection.
///
/// Every call is serialised by a recursive lock, so the database can be shared between the
/// main actor (UI) and the automation engine's actor.
public final class SQLiteDatabase: @unchecked Sendable {
    private var handle: OpaquePointer?
    private let lock = NSRecursiveLock()
    public let path: String

    /// Opens (creating if needed) the database at `path`. Pass ":memory:" for a private in-memory store.
    public init(path: String) throws {
        self.path = path
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let result = sqlite3_open_v2(path, &db, flags, nil)
        guard result == SQLITE_OK, let db else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "code \(result)"
            if let db { sqlite3_close(db) }
            throw SQLiteError.openFailed(message)
        }
        handle = db
        sqlite3_busy_timeout(db, 2_000)
        try execute("PRAGMA foreign_keys = ON;")
        if path != ":memory:" {
            try execute("PRAGMA journal_mode = WAL;")
        }
    }

    public static func inMemory() throws -> SQLiteDatabase {
        try SQLiteDatabase(path: ":memory:")
    }

    deinit {
        if let handle { sqlite3_close_v2(handle) }
    }

    private var errorMessage: String {
        handle.map { String(cString: sqlite3_errmsg($0)) } ?? "database is closed"
    }

    /// Runs one or more statements that take no parameters.
    public func execute(_ sql: String) throws {
        lock.lock(); defer { lock.unlock() }
        var errorPointer: UnsafeMutablePointer<CChar>?
        let result = sqlite3_exec(handle, sql, nil, nil, &errorPointer)
        if result != SQLITE_OK {
            let message = errorPointer.map { String(cString: $0) } ?? errorMessage
            sqlite3_free(errorPointer)
            throw SQLiteError.stepFailed(message: message, sql: sql)
        }
    }

    /// Runs a single statement and returns the number of rows changed.
    @discardableResult
    public func run(_ sql: String, _ parameters: [SQLiteValue] = []) throws -> Int {
        lock.lock(); defer { lock.unlock() }
        let statement = try prepare(sql, parameters)
        defer { sqlite3_finalize(statement) }
        let result = sqlite3_step(statement)
        guard result == SQLITE_DONE || result == SQLITE_ROW else {
            throw SQLiteError.stepFailed(message: errorMessage, sql: sql)
        }
        return Int(sqlite3_changes(handle))
    }

    /// Runs a query and returns every row.
    public func query(_ sql: String, _ parameters: [SQLiteValue] = []) throws -> [SQLiteRow] {
        lock.lock(); defer { lock.unlock() }
        let statement = try prepare(sql, parameters)
        defer { sqlite3_finalize(statement) }
        var rows: [SQLiteRow] = []
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { break }
            guard result == SQLITE_ROW else {
                throw SQLiteError.stepFailed(message: errorMessage, sql: sql)
            }
            var values: [String: SQLiteValue] = [:]
            for index in 0..<sqlite3_column_count(statement) {
                let name = String(cString: sqlite3_column_name(statement, index))
                switch sqlite3_column_type(statement, index) {
                case SQLITE_INTEGER:
                    values[name] = .integer(sqlite3_column_int64(statement, index))
                case SQLITE_FLOAT:
                    values[name] = .real(sqlite3_column_double(statement, index))
                case SQLITE_TEXT:
                    values[name] = .text(String(cString: sqlite3_column_text(statement, index)))
                default:
                    values[name] = .null
                }
            }
            rows.append(SQLiteRow(values: values))
        }
        return rows
    }

    /// Runs `body` inside a transaction, rolling back if it throws.
    public func transaction<T>(_ body: () throws -> T) throws -> T {
        lock.lock(); defer { lock.unlock() }
        try execute("BEGIN IMMEDIATE TRANSACTION;")
        do {
            let value = try body()
            try execute("COMMIT;")
            return value
        } catch {
            try? execute("ROLLBACK;")
            throw error
        }
    }

    public var userVersion: Int {
        get { (try? query("PRAGMA user_version;").first?.int("user_version")) ?? 0 }
    }

    public func setUserVersion(_ version: Int) throws {
        try execute("PRAGMA user_version = \(version);")
    }

    // MARK: - Private

    /// SQLite's SQLITE_TRANSIENT: tells SQLite to copy bound text immediately.
    private static var transient: sqlite3_destructor_type {
        unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    }

    private func prepare(_ sql: String, _ parameters: [SQLiteValue]) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw SQLiteError.prepareFailed(message: errorMessage, sql: sql)
        }
        for (offset, value) in parameters.enumerated() {
            let index = Int32(offset + 1)
            let result: Int32
            switch value {
            case .null: result = sqlite3_bind_null(statement, index)
            case .integer(let i): result = sqlite3_bind_int64(statement, index, i)
            case .real(let d): result = sqlite3_bind_double(statement, index, d)
            case .text(let s): result = sqlite3_bind_text(statement, index, s, -1, Self.transient)
            }
            if result != SQLITE_OK {
                sqlite3_finalize(statement)
                throw SQLiteError.bindFailed(message: errorMessage)
            }
        }
        return statement
    }
}
