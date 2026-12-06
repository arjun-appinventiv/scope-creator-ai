import Foundation

/// Schema migrations, tracked with `PRAGMA user_version`.
public enum Migrations {
    public static let currentVersion = 3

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
        // Diagnostics Lab. Generated and received events live in separate tables on purpose:
        // each side is recorded independently and only compared at report time.
        2: """
        CREATE TABLE IF NOT EXISTS diag_sessions (
            id             TEXT PRIMARY KEY,
            started_at     REAL NOT NULL,
            ended_at       REAL,
            outcome        TEXT,
            plan           TEXT NOT NULL,
            target_name    TEXT NOT NULL,
            error_message  TEXT
        );
        CREATE INDEX IF NOT EXISTS idx_diag_sessions_started ON diag_sessions(started_at DESC);
        CREATE TABLE IF NOT EXISTS diag_generated (
            id             INTEGER PRIMARY KEY AUTOINCREMENT,
            session_id     TEXT NOT NULL REFERENCES diag_sessions(id) ON DELETE CASCADE,
            sequence       INTEGER NOT NULL,
            kind           TEXT NOT NULL,
            timestamp      REAL NOT NULL,
            source         TEXT NOT NULL,
            target         TEXT NOT NULL,
            status         TEXT NOT NULL,
            error_message  TEXT,
            x              REAL,
            y              REAL
        );
        CREATE INDEX IF NOT EXISTS idx_diag_generated_session ON diag_generated(session_id, sequence);
        CREATE TABLE IF NOT EXISTS diag_received (
            id             INTEGER PRIMARY KEY AUTOINCREMENT,
            session_id     TEXT NOT NULL REFERENCES diag_sessions(id) ON DELETE CASCADE,
            kind           TEXT NOT NULL,
            timestamp      REAL NOT NULL,
            sequence       INTEGER,
            source         TEXT NOT NULL,
            detail         TEXT NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_diag_received_session ON diag_received(session_id, timestamp);
        """,
        // Diagnostics analytics. Additive only: existing rows keep their values and the new columns are NULL.
        3: """
        ALTER TABLE diag_generated ADD COLUMN dispatched_at REAL;
        ALTER TABLE diag_generated ADD COLUMN reason TEXT;
        CREATE TABLE IF NOT EXISTS diag_session_events (
            id          INTEGER PRIMARY KEY AUTOINCREMENT,
            session_id  TEXT NOT NULL REFERENCES diag_sessions(id) ON DELETE CASCADE,
            timestamp   REAL NOT NULL,
            kind        TEXT NOT NULL,
            detail      TEXT NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_diag_session_events_session ON diag_session_events(session_id, timestamp);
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
