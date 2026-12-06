import XCTest
@testable import MotionLabCore

final class PersistenceTests: XCTestCase {
    private func makeDatabase() throws -> SQLiteDatabase {
        try DatabaseLocation.openInMemory()
    }

    func testMigrationIsIdempotent() throws {
        let db = try makeDatabase()
        XCTAssertEqual(db.userVersion, Migrations.currentVersion)
        try Migrations.migrate(db)
        XCTAssertEqual(db.userVersion, Migrations.currentVersion)
    }

    func testProfileCRUD() throws {
        let repo = ProfileRepository(database: try makeDatabase())
        XCTAssertTrue(try repo.seedDefaultsIfEmpty())
        XCTAssertFalse(try repo.seedDefaultsIfEmpty())
        XCTAssertEqual(try repo.count(), 2)

        var profile = AutomationProfile(name: "Custom")
        profile.mouse.pattern = .straight
        profile.schedule.sessionCount = 4
        let stored = try repo.save(profile)
        XCTAssertEqual(try repo.profile(id: profile.id), stored)

        var edited = stored
        edited.name = "Custom Renamed"
        edited.keyboard.isEnabled = true
        try repo.save(edited)
        let loaded = try XCTUnwrap(repo.profile(id: profile.id))
        XCTAssertEqual(loaded.name, "Custom Renamed")
        XCTAssertTrue(loaded.keyboard.isEnabled)
        XCTAssertEqual(try repo.count(), 3)

        try repo.delete(id: profile.id)
        XCTAssertNil(try repo.profile(id: profile.id))
        XCTAssertEqual(try repo.all().map(\.name), ["Gentle Curves", "Typing Smoke Test"])
    }

    func testSaveClampsValues() throws {
        let repo = ProfileRepository(database: try makeDatabase())
        var profile = AutomationProfile(name: "Clamp")
        profile.schedule.sessionCount = 0
        let stored = try repo.save(profile)
        XCTAssertEqual(stored.schedule.sessionCount, 1)
    }

    func testSessionLifecycleAndSummary() throws {
        let repo = HistoryRepository(database: try makeDatabase())
        let first = SessionRecord(profileID: UUID(), profileName: "P", targetName: "TextEdit",
                                  targetBundleIdentifier: "com.apple.TextEdit", startedAt: Date(timeIntervalSince1970: 1_000))
        try repo.sessionStarted(first)
        try repo.sessionCheckpoint(id: first.id, duration: 5, counters: SessionCounters(mouseEvents: 10))
        try repo.log(sessionID: first.id, level: .warning, message: "focus lost", at: Date())
        try repo.sessionFinished(id: first.id, endedAt: Date(timeIntervalSince1970: 1_060), duration: 60,
                                 counters: SessionCounters(mouseEvents: 100, keyboardEvents: 20, blockedKeystrokes: 2),
                                 reason: .completed, errorMessage: nil)

        let second = SessionRecord(profileID: nil, profileName: "P", targetName: "Notes", targetBundleIdentifier: nil,
                                   startedAt: Date(timeIntervalSince1970: 2_000))
        try repo.sessionStarted(second)
        try repo.sessionFinished(id: second.id, endedAt: Date(timeIntervalSince1970: 2_010), duration: 10,
                                 counters: SessionCounters(mouseEvents: 5, keyboardEvents: 1),
                                 reason: .targetLost, errorMessage: "lost")

        // A session in progress is not counted in the summary.
        let running = SessionRecord(profileID: nil, profileName: "P", targetName: "X", targetBundleIdentifier: nil,
                                    startedAt: Date(timeIntervalSince1970: 3_000))
        try repo.sessionStarted(running)
        try repo.sessionCheckpoint(id: running.id, duration: 3, counters: SessionCounters(mouseEvents: 999))

        let summary = try repo.summary()
        XCTAssertEqual(summary, HistorySummary(totalSessions: 2, completedSessions: 1, interruptedSessions: 1,
                                               totalMouseEvents: 105, totalKeyboardEvents: 21, totalActiveTime: 70))

        let sessions = try repo.sessions()
        XCTAssertEqual(sessions.map(\.id), [running.id, second.id, first.id])
        let loaded = try XCTUnwrap(repo.session(id: first.id))
        XCTAssertEqual(loaded.counters, SessionCounters(mouseEvents: 100, keyboardEvents: 20, blockedKeystrokes: 2))
        XCTAssertEqual(loaded.endReason, .completed)
        XCTAssertEqual(loaded.duration, 60)
        XCTAssertEqual(try repo.session(id: second.id)?.errorMessage, "lost")
        XCTAssertEqual(try repo.logEntries(sessionID: first.id).map(\.message), ["focus lost"])
    }

    func testFinishedSessionIsNotOverwritten() throws {
        let repo = HistoryRepository(database: try makeDatabase())
        let record = SessionRecord(profileID: nil, profileName: "P", targetName: "T", targetBundleIdentifier: nil,
                                   startedAt: Date())
        try repo.sessionStarted(record)
        try repo.sessionFinished(id: record.id, endedAt: Date(), duration: 4, counters: SessionCounters(),
                                 reason: .appTerminated, errorMessage: nil)
        try repo.sessionFinished(id: record.id, endedAt: Date(), duration: 9, counters: SessionCounters(),
                                 reason: .emergencyStop, errorMessage: nil)
        XCTAssertEqual(try repo.session(id: record.id)?.endReason, .appTerminated)
    }

    func testCrashRecoveryClosesOpenSessions() throws {
        let repo = HistoryRepository(database: try makeDatabase())
        let record = SessionRecord(profileID: nil, profileName: "P", targetName: "T", targetBundleIdentifier: nil,
                                   startedAt: Date(timeIntervalSince1970: 500))
        try repo.sessionStarted(record)
        try repo.sessionCheckpoint(id: record.id, duration: 12, counters: SessionCounters(mouseEvents: 7))
        XCTAssertEqual(try repo.recoverUnfinishedSessions(), 1)
        XCTAssertEqual(try repo.recoverUnfinishedSessions(), 0)
        let recovered = try XCTUnwrap(repo.session(id: record.id))
        XCTAssertEqual(recovered.endReason, .crashRecovered)
        XCTAssertEqual(recovered.endedAt, Date(timeIntervalSince1970: 512))
        XCTAssertEqual(recovered.counters.mouseEvents, 7)
        XCTAssertEqual(try repo.logEntries(sessionID: record.id).first?.level, .error)
    }

    func testDeleteCascadesToLog() throws {
        let db = try makeDatabase()
        let repo = HistoryRepository(database: db)
        let record = SessionRecord(profileID: nil, profileName: "P", targetName: "T", targetBundleIdentifier: nil,
                                   startedAt: Date())
        try repo.sessionStarted(record)
        try repo.log(sessionID: record.id, level: .info, message: "hello", at: Date())
        try repo.sessionFinished(id: record.id, endedAt: Date(), duration: 1, counters: SessionCounters(),
                                 reason: .completed, errorMessage: nil)
        try repo.clearFinished()
        XCTAssertTrue(try repo.sessions().isEmpty)
        XCTAssertEqual(try db.query("SELECT COUNT(*) AS n FROM session_log;").first?.int("n"), 0)
    }

    func testSettingsRoundTrip() throws {
        let repo = SettingsRepository(database: try makeDatabase())
        XCTAssertEqual(repo.load(), AppSettings())
        let settings = AppSettings(hasAcceptedUsagePolicy: true, focusLossGracePeriod: 3, emergencyHotkeyEnabled: false,
                                   stopOnPhysicalInput: true, showFloatingControls: false, launchAtLogin: false,
                                   lastProfileID: UUID())
        try repo.save(settings)
        XCTAssertEqual(repo.load(), settings)
    }

    /// Acceptance: "Session history persists after restarting the application."
    func testHistoryAndProfilesPersistAcrossReopen() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("motionlab.sqlite")

        let sessionID: UUID
        let profileID: UUID
        do {
            let db = try DatabaseLocation.open(at: url)
            let history = HistoryRepository(database: db)
            let profiles = ProfileRepository(database: db)
            profileID = try profiles.save(AutomationProfile(name: "Persisted")).id
            let record = SessionRecord(profileID: profileID, profileName: "Persisted", targetName: "T",
                                       targetBundleIdentifier: nil, startedAt: Date())
            sessionID = record.id
            try history.sessionStarted(record)
            try history.sessionFinished(id: record.id, endedAt: Date(), duration: 30,
                                        counters: SessionCounters(mouseEvents: 42), reason: .completed, errorMessage: nil)
        }

        let reopened = try DatabaseLocation.open(at: url)
        XCTAssertEqual(try HistoryRepository(database: reopened).session(id: sessionID)?.counters.mouseEvents, 42)
        XCTAssertEqual(try ProfileRepository(database: reopened).profile(id: profileID)?.name, "Persisted")
    }

    func testTransactionRollsBack() throws {
        let db = try makeDatabase()
        struct Boom: Error {}
        XCTAssertThrowsError(try db.transaction {
            try db.run("INSERT INTO settings (key, value) VALUES ('a', 'b');")
            throw Boom()
        })
        XCTAssertEqual(try db.query("SELECT COUNT(*) AS n FROM settings;").first?.int("n"), 0)
    }

    func testBadSQLThrows() throws {
        let db = try makeDatabase()
        XCTAssertThrowsError(try db.query("SELECT * FROM missing_table;"))
    }
}
