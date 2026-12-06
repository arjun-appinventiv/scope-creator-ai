import Foundation

private func makeEncoder() -> JSONEncoder {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .millisecondsSince1970
    encoder.outputFormatting = [.sortedKeys]
    return encoder
}

private func makeDecoder() -> JSONDecoder {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .millisecondsSince1970
    return decoder
}

private func wholeMilliseconds(_ date: Date) -> Date {
    Date(timeIntervalSince1970: (date.timeIntervalSince1970 * 1000).rounded() / 1000)
}

// MARK: - Profiles

/// Stores automation profiles as JSON payloads keyed by id.
public final class ProfileRepository: Sendable {
    private let database: SQLiteDatabase

    public init(database: SQLiteDatabase) {
        self.database = database
    }

    public func all() throws -> [AutomationProfile] {
        let decoder = makeDecoder()
        return try database.query("SELECT payload FROM profiles ORDER BY name COLLATE NOCASE ASC;")
            .compactMap { row in
                guard let payload = row.string("payload") else { return nil }
                return try? decoder.decode(AutomationProfile.self, from: Data(payload.utf8))
            }
    }

    public func profile(id: UUID) throws -> AutomationProfile? {
        let rows = try database.query("SELECT payload FROM profiles WHERE id = ?;", [SQLiteValue(id)])
        guard let payload = rows.first?.string("payload") else { return nil }
        return try makeDecoder().decode(AutomationProfile.self, from: Data(payload.utf8))
    }

    /// Inserts or replaces the profile. Returns the stored (clamped, timestamped) copy.
    @discardableResult
    public func save(_ profile: AutomationProfile, now: Date = Date()) throws -> AutomationProfile {
        var stored = profile.clamped()
        // Whole milliseconds survive the JSON round trip exactly, so the returned copy equals what is read back.
        stored.createdAt = wholeMilliseconds(stored.createdAt)
        stored.updatedAt = wholeMilliseconds(now)
        let payload = String(decoding: try makeEncoder().encode(stored), as: UTF8.self)
        try database.run(
            """
            INSERT INTO profiles (id, name, payload, updated_at) VALUES (?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET name = excluded.name, payload = excluded.payload,
                                          updated_at = excluded.updated_at;
            """,
            [SQLiteValue(stored.id), .text(stored.name), .text(payload), SQLiteValue(stored.updatedAt)]
        )
        return stored
    }

    public func delete(id: UUID) throws {
        try database.run("DELETE FROM profiles WHERE id = ?;", [SQLiteValue(id)])
    }

    public func count() throws -> Int {
        try database.query("SELECT COUNT(*) AS n FROM profiles;").first?.int("n") ?? 0
    }

    /// Creates the default profiles when the store is empty. Returns true if it seeded.
    @discardableResult
    public func seedDefaultsIfEmpty() throws -> Bool {
        guard try count() == 0 else { return false }
        for profile in AutomationProfile.defaultProfiles() {
            try save(profile)
        }
        return true
    }
}

// MARK: - Session history

/// Receives session lifecycle events from the automation engine.
public protocol SessionRecorder: Sendable {
    func sessionStarted(_ record: SessionRecord) throws
    func sessionCheckpoint(id: UUID, duration: TimeInterval, counters: SessionCounters) throws
    func sessionFinished(id: UUID, endedAt: Date, duration: TimeInterval, counters: SessionCounters,
                         reason: EndReason, errorMessage: String?) throws
    func log(sessionID: UUID, level: LogLevel, message: String, at date: Date) throws
}

/// Persists sessions and their logs in SQLite.
public final class HistoryRepository: SessionRecorder {
    private let database: SQLiteDatabase

    public init(database: SQLiteDatabase) {
        self.database = database
    }

    public func sessionStarted(_ record: SessionRecord) throws {
        try database.run(
            """
            INSERT INTO sessions (id, profile_id, profile_name, target_name, target_bundle_id, started_at,
                                  ended_at, duration, mouse_events, keyboard_events, blocked_events,
                                  end_reason, error_message)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
            """,
            [
                SQLiteValue(record.id), SQLiteValue(record.profileID), .text(record.profileName),
                .text(record.targetName), SQLiteValue(record.targetBundleIdentifier),
                SQLiteValue(record.startedAt), SQLiteValue(record.endedAt), .real(record.duration),
                SQLiteValue(record.counters.mouseEvents), SQLiteValue(record.counters.keyboardEvents),
                SQLiteValue(record.counters.blockedKeystrokes), SQLiteValue(record.endReason?.rawValue),
                SQLiteValue(record.errorMessage),
            ]
        )
    }

    public func sessionCheckpoint(id: UUID, duration: TimeInterval, counters: SessionCounters) throws {
        try database.run(
            """
            UPDATE sessions SET duration = ?, mouse_events = ?, keyboard_events = ?, blocked_events = ?
            WHERE id = ? AND ended_at IS NULL;
            """,
            [.real(duration), SQLiteValue(counters.mouseEvents), SQLiteValue(counters.keyboardEvents),
             SQLiteValue(counters.blockedKeystrokes), SQLiteValue(id)]
        )
    }

    public func sessionFinished(id: UUID, endedAt: Date, duration: TimeInterval, counters: SessionCounters,
                                reason: EndReason, errorMessage: String?) throws {
        try database.run(
            """
            UPDATE sessions SET ended_at = ?, duration = ?, mouse_events = ?, keyboard_events = ?,
                                blocked_events = ?, end_reason = ?, error_message = ?
            WHERE id = ? AND ended_at IS NULL;
            """,
            [SQLiteValue(endedAt), .real(duration), SQLiteValue(counters.mouseEvents),
             SQLiteValue(counters.keyboardEvents), SQLiteValue(counters.blockedKeystrokes),
             .text(reason.rawValue), SQLiteValue(errorMessage), SQLiteValue(id)]
        )
    }

    public func log(sessionID: UUID, level: LogLevel, message: String, at date: Date = Date()) throws {
        try database.run(
            "INSERT INTO session_log (session_id, timestamp, level, message) VALUES (?, ?, ?, ?);",
            [SQLiteValue(sessionID), SQLiteValue(date), .text(level.rawValue), .text(message)]
        )
    }

    /// Closes sessions left open by a crash or force-quit. Called once at launch.
    /// Returns the number of sessions repaired.
    @discardableResult
    public func recoverUnfinishedSessions(now: Date = Date()) throws -> Int {
        try database.transaction {
            let open = try database.query("SELECT id FROM sessions WHERE ended_at IS NULL;")
            for row in open {
                guard let id = row.uuid("id") else { continue }
                try log(sessionID: id, level: .error,
                        message: "MotionLab exited before this session finished. Marked as interrupted at next launch.",
                        at: now)
            }
            try database.run(
                """
                UPDATE sessions SET ended_at = started_at + duration, end_reason = ?
                WHERE ended_at IS NULL;
                """,
                [.text(EndReason.crashRecovered.rawValue)]
            )
            return open.count
        }
    }

    public func sessions(limit: Int = 500) throws -> [SessionRecord] {
        try database.query("SELECT * FROM sessions ORDER BY started_at DESC LIMIT ?;", [SQLiteValue(limit)])
            .compactMap(Self.record(from:))
    }

    public func session(id: UUID) throws -> SessionRecord? {
        try database.query("SELECT * FROM sessions WHERE id = ?;", [SQLiteValue(id)]).first.flatMap(Self.record(from:))
    }

    public func logEntries(sessionID: UUID) throws -> [SessionLogEntry] {
        try database.query(
            "SELECT * FROM session_log WHERE session_id = ? ORDER BY id ASC;", [SQLiteValue(sessionID)]
        ).compactMap { row in
            guard let sessionID = row.uuid("session_id"), let timestamp = row.date("timestamp"),
                  let level = row.string("level").flatMap(LogLevel.init(rawValue:)),
                  let message = row.string("message") else { return nil }
            return SessionLogEntry(id: row.int64("id"), sessionID: sessionID, timestamp: timestamp,
                                   level: level, message: message)
        }
    }

    /// Lifetime totals over finished sessions.
    public func summary() throws -> HistorySummary {
        let row = try database.query(
            """
            SELECT COUNT(*) AS total,
                   COALESCE(SUM(CASE WHEN end_reason = ? THEN 1 ELSE 0 END), 0) AS completed,
                   COALESCE(SUM(CASE WHEN end_reason NOT IN (?, ?) THEN 1 ELSE 0 END), 0) AS interrupted,
                   COALESCE(SUM(mouse_events), 0) AS mouse,
                   COALESCE(SUM(keyboard_events), 0) AS keyboard,
                   COALESCE(SUM(duration), 0) AS active
            FROM sessions WHERE ended_at IS NOT NULL;
            """,
            [.text(EndReason.completed.rawValue), .text(EndReason.completed.rawValue),
             .text(EndReason.userStopped.rawValue)]
        ).first
        guard let row else { return HistorySummary() }
        return HistorySummary(
            totalSessions: row.int("total"),
            completedSessions: row.int("completed"),
            interruptedSessions: row.int("interrupted"),
            totalMouseEvents: row.int("mouse"),
            totalKeyboardEvents: row.int("keyboard"),
            totalActiveTime: row.double("active") ?? 0
        )
    }

    public func deleteSession(id: UUID) throws {
        try database.run("DELETE FROM sessions WHERE id = ? AND ended_at IS NOT NULL;", [SQLiteValue(id)])
    }

    /// Deletes every finished session. A session in progress is kept.
    public func clearFinished() throws {
        try database.run("DELETE FROM sessions WHERE ended_at IS NOT NULL;")
    }

    private static func record(from row: SQLiteRow) -> SessionRecord? {
        guard let id = row.uuid("id"), let startedAt = row.date("started_at") else { return nil }
        return SessionRecord(
            id: id,
            profileID: row.uuid("profile_id"),
            profileName: row.string("profile_name") ?? "",
            targetName: row.string("target_name") ?? "",
            targetBundleIdentifier: row.string("target_bundle_id"),
            startedAt: startedAt,
            endedAt: row.date("ended_at"),
            duration: row.double("duration") ?? 0,
            counters: SessionCounters(mouseEvents: row.int("mouse_events"),
                                      keyboardEvents: row.int("keyboard_events"),
                                      blockedKeystrokes: row.int("blocked_events")),
            endReason: row.string("end_reason").flatMap(EndReason.init(rawValue:)),
            errorMessage: row.string("error_message")
        )
    }
}

// MARK: - Settings

public final class SettingsRepository: Sendable {
    private let database: SQLiteDatabase
    private static let key = "app_settings"

    public init(database: SQLiteDatabase) {
        self.database = database
    }

    public func load() -> AppSettings {
        guard let payload = try? database.query("SELECT value FROM settings WHERE key = ?;", [.text(Self.key)])
            .first?.string("value"),
              let settings = try? makeDecoder().decode(AppSettings.self, from: Data(payload.utf8))
        else { return AppSettings() }
        return settings
    }

    public func save(_ settings: AppSettings) throws {
        let payload = String(decoding: try makeEncoder().encode(settings), as: UTF8.self)
        try database.run(
            "INSERT INTO settings (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value;",
            [.text(Self.key), .text(payload)]
        )
    }
}
