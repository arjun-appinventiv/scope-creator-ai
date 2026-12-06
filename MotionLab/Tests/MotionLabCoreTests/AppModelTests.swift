import XCTest
@testable import MotionLabCore

@MainActor
final class AppModelTests: XCTestCase {
    private var environment: FakeEnvironment!
    private var sink: RecordingSink!
    private var database: SQLiteDatabase!

    override func setUp() async throws {
        environment = FakeEnvironment()
        environment.candidates = [testTarget]
        sink = RecordingSink(environment: environment)
        database = try DatabaseLocation.openInMemory()
    }

    private func makeModel(factor: Double = 40) -> AppModel {
        let model = AppModel(dependencies: AppDependencies(database: database, environment: environment, sink: sink,
                                                           clock: FastClock(factor: factor)))
        model.bootstrap()
        return model
    }

    func testBootstrapSeedsProfilesAndSelectsOne() async {
        let model = makeModel()
        XCTAssertEqual(model.profiles.count, 2)
        XCTAssertNotNil(model.selectedProfile)
        XCTAssertFalse(model.settings.hasAcceptedUsagePolicy)
        XCTAssertEqual(model.metrics.status, "Idle")
    }

    func testStartIsBlockedUntilConsentPermissionAndTarget() async {
        let model = makeModel()
        XCTAssertEqual(model.startBlocker, "Accept the authorised-use notice first.")
        model.acceptUsagePolicy()

        environment.setPermission(false)
        model.refreshPermission()
        XCTAssertEqual(model.startBlocker, "Grant Accessibility permission in Settings.")

        environment.setPermission(true)
        model.refreshPermission()
        XCTAssertEqual(model.startBlocker, "Choose a test application.")

        await model.startAutomation()
        XCTAssertEqual(model.errorMessage, "Choose a test application.")
        XCTAssertTrue(sink.moves.isEmpty)

        await model.refreshTargets()
        model.selectedTarget = model.availableTargets.first
        XCTAssertNil(model.startBlocker)
    }

    func testFullRunUpdatesDashboardAndHistory() async throws {
        let model = makeModel()
        model.acceptUsagePolicy()
        await model.refreshTargets()
        model.selectedTarget = testTarget
        var profile = try XCTUnwrap(model.selectedProfile)
        profile.schedule = ScheduleSettings(sessionDuration: 5, pauseBetweenSessions: 0, sessionCount: 2)
        profile.mouse.interval = 0.2
        profile.mouse.movementDuration = 0.2
        XCTAssertNotNil(model.saveProfile(profile))

        await model.startAutomation()
        XCTAssertNil(model.errorMessage)
        await model.engine.waitUntilIdle()
        let done = await eventually { await MainActor.run { model.snapshot.phase == .idle && model.summary.totalSessions == 2 } }
        XCTAssertTrue(done)

        let metrics = model.metrics
        XCTAssertEqual(metrics.completedSessions, 2)
        XCTAssertEqual(metrics.totalMouseEvents, sink.moves.count)
        XCTAssertEqual(metrics.totalKeyboardEvents, 0)
        XCTAssertEqual(model.sessions.count, 2)
        XCTAssertFalse(model.liveLog.isEmpty)
    }

    func testDashboardMetricsAddLiveSessionToTotals() async {
        var snapshot = EngineSnapshot()
        snapshot.phase = .running
        snapshot.profileName = "Running Profile"
        snapshot.sessionStartedAt = Date()
        snapshot.activeElapsed = 12
        snapshot.counters = SessionCounters(mouseEvents: 5, keyboardEvents: 3)
        let summary = HistorySummary(totalSessions: 4, completedSessions: 3, totalMouseEvents: 100, totalKeyboardEvents: 10)
        let metrics = DashboardMetrics.make(summary: summary, snapshot: snapshot, selectedProfileName: "Other")
        XCTAssertEqual(metrics.totalMouseEvents, 105)
        XCTAssertEqual(metrics.totalKeyboardEvents, 13)
        XCTAssertEqual(metrics.completedSessions, 3)
        XCTAssertEqual(metrics.currentSessionActiveTime, 12)
        XCTAssertEqual(metrics.profileName, "Running Profile")
        XCTAssertEqual(metrics.status, "Running")

        snapshot.sessionStartedAt = nil
        snapshot.phase = .betweenSessions
        let between = DashboardMetrics.make(summary: summary, snapshot: snapshot, selectedProfileName: "Other")
        XCTAssertEqual(between.totalMouseEvents, 100, "a finished session is already in the summary")
    }

    func testProfileManagement() async throws {
        let model = makeModel()
        let created = try XCTUnwrap(model.createProfile())
        XCTAssertEqual(created.name, "New Profile")
        XCTAssertEqual(model.selectedProfileID, created.id)
        XCTAssertEqual(model.createProfile()?.name, "New Profile 2")

        let copy = try XCTUnwrap(model.duplicateProfile(id: created.id))
        XCTAssertEqual(copy.name, "New Profile Copy")

        var clash = copy
        clash.name = "new profile"
        XCTAssertNil(model.saveProfile(clash), "names are unique, case-insensitively")
        XCTAssertNotNil(model.errorMessage)

        model.deleteProfile(id: created.id)
        XCTAssertFalse(model.profiles.contains { $0.id == created.id })
        XCTAssertNotEqual(model.selectedProfileID, created.id)
    }

    func testSelectedProfileAndSettingsPersistAcrossModels() async throws {
        let first = makeModel()
        let profile = try XCTUnwrap(first.profiles.last)
        first.selectedProfileID = profile.id
        first.updateSettings { $0.focusLossGracePeriod = 99; $0.stopOnPhysicalInput = true }
        XCTAssertEqual(first.settings.focusLossGracePeriod, 60, "clamped")

        let second = makeModel()
        XCTAssertEqual(second.selectedProfileID, profile.id)
        XCTAssertTrue(second.settings.stopOnPhysicalInput)
    }

    func testPreferredTargetIsAdoptedWhenProfileIsLoaded() async throws {
        let model = makeModel()
        await model.refreshTargets()
        XCTAssertNil(model.selectedTarget)
        var profile = try XCTUnwrap(model.profiles.first)
        profile.preferredTarget = testTarget.descriptor
        model.saveProfile(profile)
        model.selectedProfileID = model.profiles.last?.id
        model.selectedProfileID = profile.id
        XCTAssertEqual(model.selectedTarget, testTarget)
    }

    func testShutdownRecordsInterruptedSessionAndStopsEvents() async throws {
        let model = makeModel(factor: 1)
        model.acceptUsagePolicy()
        model.selectedTarget = testTarget
        await model.startAutomation()
        let sink = self.sink!
        let running = await eventually { await MainActor.run { model.snapshot.sessionStartedAt != nil } && sink.moves.count > 2 }
        XCTAssertTrue(running)

        model.shutdown()
        let countAtShutdown = sink.total
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertLessThanOrEqual(sink.total, countAtShutdown + 1)

        let session = try XCTUnwrap(model.historyRepository.sessions().first)
        XCTAssertEqual(session.endReason, .appTerminated)
    }

    func testCrashRecoveryOnBootstrap() async throws {
        let history = HistoryRepository(database: database)
        try history.sessionStarted(SessionRecord(profileID: nil, profileName: "P", targetName: "T",
                                                 targetBundleIdentifier: nil, startedAt: Date()))
        let model = makeModel()
        XCTAssertEqual(model.recoveredSessionCount, 1)
        XCTAssertEqual(model.sessions.first?.endReason, .crashRecovered)
    }

    func testProfileEditorModel() async throws {
        let model = makeModel()
        let editor = ProfileEditorModel(profile: try XCTUnwrap(model.profiles.first))
        XCTAssertFalse(editor.isDirty)
        editor.draft.mouse.pattern = .straight
        XCTAssertTrue(editor.isDirty)
        XCTAssertTrue(editor.canSave)
        editor.draft.name = ""
        XCTAssertFalse(editor.canSave)
        editor.revert()
        XCTAssertFalse(editor.isDirty)
        editor.draft.notes = "changed"
        XCTAssertTrue(editor.save(using: model))
        XCTAssertFalse(editor.isDirty)
        XCTAssertEqual(model.profiles.first { $0.id == editor.draft.id }?.notes, "changed")
    }
}
