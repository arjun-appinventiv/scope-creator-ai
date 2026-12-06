import Foundation

/// The part of the diagnostics store the engine writes to.
public protocol DiagnosticsRecorder: Sendable {
    func sessionStarted(_ session: DiagnosticSessionRecord) throws
    func recordGenerated(_ event: GeneratedEventRecord) throws
    func sessionFinished(id: UUID, endedAt: Date, outcome: DiagnosticOutcome, errorMessage: String?) throws
    func recordSessionEvent(_ event: DiagnosticSessionEvent) throws
}

/// SQLite storage for the Diagnostics Lab: sessions, the generated-event log and the
/// received-event log. The two logs are written independently and never reference each other.
public final class DiagnosticsRepository: DiagnosticsRecorder, Sendable {
    private let database: SQLiteDatabase
    private static let planKey = "diagnostics_plan"

    public init(database: SQLiteDatabase) {
        self.database = database
    }

    // MARK: - Sessions

    public func sessionStarted(_ session: DiagnosticSessionRecord) throws {
        try database.run(
            """
            INSERT INTO diag_sessions (id, started_at, ended_at, outcome, plan, target_name, error_message)
            VALUES (?, ?, ?, ?, ?, ?, ?);
            """,
            [SQLiteValue(session.id), SQLiteValue(session.startedAt), SQLiteValue(session.endedAt),
             SQLiteValue(session.outcome?.rawValue), .text(try encode(session.plan)), .text(session.targetName),
             SQLiteValue(session.errorMessage)]
        )
    }

    /// Records the end of a session. Only the first call for a session has any effect.
    public func sessionFinished(id: UUID, endedAt: Date, outcome: DiagnosticOutcome, errorMessage: String?) throws {
        try database.run(
            "UPDATE diag_sessions SET ended_at = ?, outcome = ?, error_message = ? WHERE id = ? AND ended_at IS NULL;",
            [SQLiteValue(endedAt), .text(outcome.rawValue), SQLiteValue(errorMessage), SQLiteValue(id)]
        )
    }

    /// Closes sessions left open by a crash. Returns how many there were.
    @discardableResult
    public func recoverUnfinished() throws -> Int {
        try database.transaction {
            let count = try database.query("SELECT COUNT(*) AS n FROM diag_sessions WHERE ended_at IS NULL;")
                .first?.int("n") ?? 0
            try database.run(
                """
                UPDATE diag_sessions
                SET ended_at = COALESCE((SELECT MAX(timestamp) FROM diag_generated g
                                         WHERE g.session_id = diag_sessions.id), started_at),
                    outcome = ?
                WHERE ended_at IS NULL;
                """,
                [.text(DiagnosticOutcome.crashRecovered.rawValue)]
            )
            return count
        }
    }

    public func session(id: UUID) throws -> DiagnosticSessionRecord? {
        try database.query("SELECT * FROM diag_sessions WHERE id = ?;", [SQLiteValue(id)])
            .first.flatMap(sessionRecord(from:))
    }

    public func sessions(limit: Int = 500) throws -> [DiagnosticSessionSummary] {
        try database.query(
            """
            SELECT s.*,
              (SELECT COUNT(*) FROM diag_generated g WHERE g.session_id = s.id) AS generated,
              (SELECT COUNT(*) FROM diag_generated g WHERE g.session_id = s.id AND g.status = 'posted') AS posted,
              (SELECT COUNT(*) FROM diag_generated g WHERE g.session_id = s.id AND g.status = 'rejected') AS rejected,
              (SELECT COUNT(*) FROM diag_generated g WHERE g.session_id = s.id AND g.status = 'failed') AS failed,
              (SELECT COUNT(*) FROM diag_received r WHERE r.session_id = s.id) AS received,
              (SELECT COUNT(DISTINCT r.sequence) FROM diag_received r
                 JOIN diag_generated g ON g.session_id = r.session_id AND g.sequence = r.sequence
                                       AND g.status = 'posted'
                 WHERE r.session_id = s.id) AS delivered
            FROM diag_sessions s ORDER BY s.started_at DESC LIMIT ?;
            """,
            [SQLiteValue(limit)]
        ).compactMap { row in
            sessionRecord(from: row).map {
                DiagnosticSessionSummary(session: $0, generated: row.int("generated"), posted: row.int("posted"),
                                         rejected: row.int("rejected"), failed: row.int("failed"),
                                         received: row.int("received"), delivered: row.int("delivered"))
            }
        }
    }

    public func deleteSession(id: UUID) throws {
        try database.run("DELETE FROM diag_sessions WHERE id = ?;", [SQLiteValue(id)])
    }

    /// Deletes every finished session; a session in progress is kept.
    public func clearFinished() throws {
        try database.run("DELETE FROM diag_sessions WHERE ended_at IS NOT NULL;")
    }

    // MARK: - Event logs

    public func recordGenerated(_ event: GeneratedEventRecord) throws {
        try database.run(
            """
            INSERT INTO diag_generated (session_id, sequence, kind, timestamp, source, target, status,
                                        error_message, x, y, dispatched_at, reason)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
            """,
            [SQLiteValue(event.sessionID), SQLiteValue(event.sequence), .text(event.kind.rawValue),
             SQLiteValue(event.timestamp), .text(event.source), .text(event.target), .text(event.status.rawValue),
             SQLiteValue(event.errorMessage), event.x.map { .real($0) } ?? .null, event.y.map { .real($0) } ?? .null,
             SQLiteValue(event.dispatchedAt), SQLiteValue(event.reason?.rawValue)]
        )
    }

    /// Stores received events in one transaction.
    public func recordReceived(_ events: [ReceivedEventRecord]) throws {
        guard !events.isEmpty else { return }
        try database.transaction {
            for event in events {
                try database.run(
                    """
                    INSERT INTO diag_received (session_id, kind, timestamp, sequence, source, detail)
                    VALUES (?, ?, ?, ?, ?, ?);
                    """,
                    [SQLiteValue(event.sessionID), .text(event.kind.rawValue), SQLiteValue(event.timestamp),
                     event.sequence.map { SQLiteValue($0) } ?? .null, .text(event.source.rawValue),
                     .text(event.detail)]
                )
            }
        }
    }

    public func generated(sessionID: UUID) throws -> [GeneratedEventRecord] {
        try database.query("SELECT * FROM diag_generated WHERE session_id = ? ORDER BY sequence;",
                           [SQLiteValue(sessionID)]).compactMap { row in
            guard let kind = DiagnosticEventKind(rawValue: row.string("kind") ?? ""),
                  let status = GeneratedEventStatus(rawValue: row.string("status") ?? ""),
                  let timestamp = row.date("timestamp") else { return nil }
            return GeneratedEventRecord(sessionID: sessionID, sequence: row.int("sequence"), kind: kind,
                                        timestamp: timestamp, source: row.string("source") ?? "",
                                        target: row.string("target") ?? "", status: status,
                                        errorMessage: row.string("error_message"),
                                        x: row.double("x"), y: row.double("y"),
                                        dispatchedAt: row.date("dispatched_at"),
                                        reason: row.string("reason").flatMap(DiagnosticRejectReason.init(rawValue:)))
        }
    }

    public func recordSessionEvent(_ event: DiagnosticSessionEvent) throws {
        try database.run(
            "INSERT INTO diag_session_events (session_id, timestamp, kind, detail) VALUES (?, ?, ?, ?);",
            [SQLiteValue(event.sessionID), SQLiteValue(event.timestamp), .text(event.kind.rawValue), .text(event.detail)]
        )
    }

    public func sessionEvents(sessionID: UUID) throws -> [DiagnosticSessionEvent] {
        try database.query("SELECT * FROM diag_session_events WHERE session_id = ? ORDER BY timestamp, id;",
                           [SQLiteValue(sessionID)]).compactMap { row in
            guard let kind = DiagnosticSessionEventKind(rawValue: row.string("kind") ?? ""),
                  let timestamp = row.date("timestamp") else { return nil }
            return DiagnosticSessionEvent(id: row.int("id"), sessionID: sessionID, timestamp: timestamp, kind: kind,
                                          detail: row.string("detail") ?? "")
        }
    }

    public func received(sessionID: UUID) throws -> [ReceivedEventRecord] {
        try database.query("SELECT * FROM diag_received WHERE session_id = ? ORDER BY timestamp, id;",
                           [SQLiteValue(sessionID)]).compactMap { row in
            guard let kind = DiagnosticEventKind(rawValue: row.string("kind") ?? ""),
                  let source = ReceivedEventSource(rawValue: row.string("source") ?? ""),
                  let timestamp = row.date("timestamp") else { return nil }
            let sequence: Int? = row.string("sequence") == nil ? nil : row.int("sequence")
            return ReceivedEventRecord(id: row.int("id"), sessionID: sessionID, kind: kind, timestamp: timestamp,
                                       sequence: sequence, source: source, detail: row.string("detail") ?? "")
        }
    }

    /// The comparison of both logs for a session. Pass `now` while the session is still running.
    public func report(sessionID: UUID, now: Date? = nil) throws -> DiagnosticsReport? {
        guard let session = try session(id: sessionID) else { return nil }
        return DiagnosticsAggregator.report(generated: try generated(sessionID: sessionID),
                                            received: try received(sessionID: sessionID),
                                            sessionEvents: try sessionEvents(sessionID: sessionID),
                                            sessionStart: session.startedAt, now: now)
    }

    /// Headline figures for several finished sessions, oldest first, for side-by-side comparison.
    public func comparison(sessionIDs: [UUID]) throws -> [DiagnosticSessionComparison] {
        var rows: [DiagnosticSessionComparison] = []
        for id in Set(sessionIDs) {
            guard let session = try session(id: id), let report = try report(sessionID: id) else { continue }
            rows.append(DiagnosticSessionComparison(session: session, report: report))
        }
        return rows.sorted { $0.session.startedAt < $1.session.startedAt }
    }

    // MARK: - Plan

    public func loadPlan() -> DiagnosticPlan {
        guard let payload = try? database.query("SELECT value FROM settings WHERE key = ?;", [.text(Self.planKey)])
            .first?.string("value"),
              let plan = try? JSONDecoder().decode(DiagnosticPlan.self, from: Data(payload.utf8))
        else { return DiagnosticPlan() }
        return plan.clamped()
    }

    public func savePlan(_ plan: DiagnosticPlan) throws {
        try database.run(
            "INSERT INTO settings (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value;",
            [.text(Self.planKey), .text(try encode(plan))]
        )
    }

    // MARK: - Helpers

    private func encode(_ plan: DiagnosticPlan) throws -> String {
        var copy = plan
        copy.kinds = Set(plan.orderedKinds)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return String(decoding: try encoder.encode(copy), as: UTF8.self)
    }

    private func sessionRecord(from row: SQLiteRow) -> DiagnosticSessionRecord? {
        guard let id = row.uuid("id"), let startedAt = row.date("started_at") else { return nil }
        let plan = row.string("plan").flatMap { try? JSONDecoder().decode(DiagnosticPlan.self, from: Data($0.utf8)) }
        return DiagnosticSessionRecord(id: id, startedAt: startedAt, endedAt: row.date("ended_at"),
                                       outcome: row.string("outcome").flatMap(DiagnosticOutcome.init(rawValue:)),
                                       plan: plan ?? DiagnosticPlan(), targetName: row.string("target_name") ?? "",
                                       errorMessage: row.string("error_message"))
    }
}
