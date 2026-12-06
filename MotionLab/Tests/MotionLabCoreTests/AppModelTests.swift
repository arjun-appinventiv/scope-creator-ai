import Foundation
import Testing
@testable import MotionLabCore

@MainActor
@Suite("App model", .serialized)
struct AppModelTests {
    let environment: FakeEnvironment
    let sink: RecordingSink
    let database: SQLiteDatabase

    init() throws {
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

    @Test func bootstrapSeedsProfilesAndSelectsOne() {
        let model = makeModel()
        #expect(model.profiles.count == 2)
        #expect(model.selectedProfile != nil)
        #expect(!model.settings.hasAcceptedUsagePolicy)
        #expect(model.metrics.status == "Idle")
    }

    @Test func startIsBlockedUntilConsentPermissionAndTarget() async {
        let model = makeModel()
        #expect(model.startBlocker == "Accept the authorised-use notice first.")
        model.acceptUsagePolicy()

        environment.setPermission(false)
        model.refreshPermission()
        #expect(model.startBlocker == "Grant Accessibility permission in Settings.")

        environment.setPermission(true)
        model.refreshPermission()
        #expect(model.startBlocker == "Choose a test application.")

        await model.startAutomation()
        #expect(model.errorMessage == "Choose a test application.")
        #expect(sink.moves.isEmpty)

        await model.refreshTargets()
        model.selectedTarget = model.availableTargets.first
        #expect(model.startBlocker == nil)
    }

    @Test func fullRunUpdatesDashboardAndHistory() async throws {
        let model = makeModel()
        model.acceptUsagePolicy()
        await model.refreshTargets()
        model.selectedTarget = testTarget
        var profile = try #require(model.selectedProfile)
        profile.schedule = ScheduleSettings(sessionDuration: 5, pauseBetweenSessions: 0, sessionCount: 2)
        profile.mouse.interval = 0.2
        profile.mouse.movementDuration = 0.2
        #expect(model.saveProfile(profile) != nil)

        await model.startAutomation()
        #expect(model.errorMessage == nil)
        await model.engine.waitUntilIdle()
        let done = await eventually {
            await MainActor.run { model.snapshot.phase == .idle && model.summary.totalSessions == 2 }
        }
        #expect(done)

        let metrics = model.metrics
        #expect(metrics.completedSessions == 2)
        #expect(metrics.totalMouseEvents == sink.moves.count)
        #expect(metrics.totalKeyboardEvents == 0)
        #expect(model.sessions.count == 2)
        #expect(!model.liveLog.isEmpty)
    }

    @Test func dashboardMetricsAddLiveSessionToTotals() {
        var snapshot = EngineSnapshot()
        snapshot.phase = .running
        snapshot.profileName = "Running Profile"
        snapshot.sessionStartedAt = Date()
        snapshot.activeElapsed = 12
        snapshot.counters = SessionCounters(mouseEvents: 5, keyboardEvents: 3)
        let summary = HistorySummary(totalSessions: 4, completedSessions: 3, totalMouseEvents: 100, totalKeyboardEvents: 10)
        let metrics = DashboardMetrics.make(summary: summary, snapshot: snapshot, selectedProfileName: "Other")
        #expect(metrics.totalMouseEvents == 105)
        #expect(metrics.totalKeyboardEvents == 13)
        #expect(metrics.completedSessions == 3)
        #expect(metrics.currentSessionActiveTime == 12)
        #expect(metrics.profileName == "Running Profile")
        #expect(metrics.status == "Running")

        snapshot.sessionStartedAt = nil
        snapshot.phase = .betweenSessions
        let between = DashboardMetrics.make(summary: summary, snapshot: snapshot, selectedProfileName: "Other")
        #expect(between.totalMouseEvents == 100, "a finished session is already in the summary")
    }

    @Test func profileManagement() throws {
        let model = makeModel()
        let created = try #require(model.createProfile())
        #expect(created.name == "New Profile")
        #expect(model.selectedProfileID == created.id)
        #expect(model.createProfile()?.name == "New Profile 2")

        let copy = try #require(model.duplicateProfile(id: created.id))
        #expect(copy.name == "New Profile Copy")

        var clash = copy
        clash.name = "new profile"
        #expect(model.saveProfile(clash) == nil, "names are unique, case-insensitively")
        #expect(model.errorMessage != nil)

        model.deleteProfile(id: created.id)
        #expect(!model.profiles.contains { $0.id == created.id })
        #expect(model.selectedProfileID != created.id)
    }

    @Test func selectedProfileAndSettingsPersistAcrossModels() throws {
        let first = makeModel()
        let profile = try #require(first.profiles.last)
        first.selectedProfileID = profile.id
        first.updateSettings { $0.focusLossGracePeriod = 99; $0.stopOnPhysicalInput = true }
        #expect(first.settings.focusLossGracePeriod == 60, "clamped")

        let second = makeModel()
        #expect(second.selectedProfileID == profile.id)
        #expect(second.settings.stopOnPhysicalInput)
    }

    @Test func preferredTargetIsAdoptedWhenProfileIsLoaded() async throws {
        let model = makeModel()
        await model.refreshTargets()
        #expect(model.selectedTarget == nil)
        var profile = try #require(model.profiles.first)
        profile.preferredTarget = testTarget.descriptor
        model.saveProfile(profile)
        model.selectedProfileID = model.profiles.last?.id
        model.selectedProfileID = profile.id
        #expect(model.selectedTarget == testTarget)
    }

    @Test func shutdownRecordsInterruptedSessionAndStopsEvents() async throws {
        let model = makeModel(factor: 1)
        model.acceptUsagePolicy()
        model.selectedTarget = testTarget
        await model.startAutomation()
        let sink = self.sink
        let running = await eventually {
            await MainActor.run { model.snapshot.sessionStartedAt != nil } && sink.moves.count > 2
        }
        #expect(running)

        model.shutdown()
        let countAtShutdown = sink.total
        try await Task.sleep(nanoseconds: 200_000_000)
        #expect(sink.total <= countAtShutdown + 1)

        let session = try #require(try model.historyRepository.sessions().first)
        #expect(session.endReason == .appTerminated)
    }

    @Test func crashRecoveryOnBootstrap() throws {
        let history = HistoryRepository(database: database)
        try history.sessionStarted(SessionRecord(profileID: nil, profileName: "P", targetName: "T",
                                                 targetBundleIdentifier: nil, startedAt: Date()))
        let model = makeModel()
        #expect(model.recoveredSessionCount == 1)
        #expect(model.sessions.first?.endReason == .crashRecovered)
    }

    @Test func profileEditorModel() throws {
        let model = makeModel()
        let editor = ProfileEditorModel(profile: try #require(model.profiles.first))
        #expect(!editor.isDirty)
        editor.draft.mouse.pattern = .straight
        #expect(editor.isDirty)
        #expect(editor.canSave)
        editor.draft.name = ""
        #expect(!editor.canSave)
        editor.revert()
        #expect(!editor.isDirty)
        editor.draft.notes = "changed"
        #expect(editor.save(using: model))
        #expect(!editor.isDirty)
        #expect(model.profiles.first { $0.id == editor.draft.id }?.notes == "changed")
    }
}
