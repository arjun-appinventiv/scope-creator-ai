import Foundation

/// Schema migrations, tracked with `PRAGMA user_version`.
public enum Migrations {
    public static let currentVersion = 1

    static let steps: [Int: String] = [
        1: """
        CREATE TABLE IF NOT EXISTS profiles (
            id          TEXT PRIMARY KEY,
            name        TEXT NOT NULL,
            payload     TEXT NOT NULL,
            updated_at  REAL NOT NULL
        );
        CREATE TABLE IF NOT EXISTS sessions (
            id               TEXT PRIMARY KEY,
            profile_id       TEXT,
            profile_name     TEXT NOT NULL,
            target_name      TEXT NOT NULL,
            target_bundle_id TEXT,
            started_at       REAL NOT NULL,
            ended_at         REAL,
            duration         REAL NOT NULL DEFAULT 0,
            mouse_events     INTEGER NOT NULL DEFAULT 0,
            keyboard_events  INTEGER NOT NULL DEFAULT 0,
            blocked_events   INTEGER NOT NULL DEFAULT 0,
            end_reason       TEXT,
            error_message    TEXT
        );
        CREATE INDEX IF NOT EXISTS idx_sessions_started_at ON sessions(started_at DESC);
        CREATE TABLE IF NOT EXISTS session_log (
            id          INTEGER PRIMARY KEY AUTOINCREMENT,
            session_id  TEXT NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
            timestamp   REAL NOT NULL,
            level       TEXT NOT NULL,
            message     TEXT NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_session_log_session ON session_log(session_id, id);
        CREATE TABLE IF NOT EXISTS settings (
            key    TEXT PRIMARY KEY,
            value  TEXT NOT NULL
        );
        """,
    ]

    public static func migrate(_ database: SQLiteDatabase) throws {
        let existing = database.userVersion
        guard existing < currentVersion else { return }
        try database.transaction {
            for version in (existing + 1)...currentVersion {
                if let sql = steps[version] {
                    try database.execute(sql)
                }
            }
            try database.setUserVersion(currentVersion)
        }
    }
}

public enum DatabaseLocation {
    /// `~/Library/Application Support/MotionLab/motionlab.sqlite` on macOS.
    public static func defaultURL(fileManager: FileManager = .default) throws -> URL {
        let base = try fileManager.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                       appropriateFor: nil, create: true)
        let directory = base.appendingPathComponent("MotionLab", isDirectory: true)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("motionlab.sqlite")
    }

    /// Opens and migrates a database.
    public static func open(at url: URL) throws -> SQLiteDatabase {
        let database = try SQLiteDatabase(path: url.path)
        try Migrations.migrate(database)
        return database
    }

    public static func openInMemory() throws -> SQLiteDatabase {
        let database = try SQLiteDatabase.inMemory()
        try Migrations.migrate(database)
        return database
    }
}
