import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Testing
@testable import MotionLabCore

// MARK: - Doubles

/// A scriptable Test Window.
final class FakeTestWindow: DiagnosticTargetProbe, @unchecked Sendable {
    private let lock = NSLock()
    private var _state: DiagnosticTargetState = .ready(captureArea: CGRect(x: 100, y: 100, width: 400, height: 300))
    private var _permission = true
    private var _activateMakesReady = true

    var targetName: String { "Fake Test Window" }

    func set(_ state: DiagnosticTargetState) { lock.lock(); _state = state; lock.unlock() }
    func setPermission(_ value: Bool) { lock.lock(); _permission = value; lock.unlock() }
    func setActivateMakesReady(_ value: Bool) { lock.lock(); _activateMakesReady = value; lock.unlock() }

    func isInputPermissionGranted() -> Bool { lock.lock(); defer { lock.unlock() }; return _permission }
    func targetState() -> DiagnosticTargetState { lock.lock(); defer { lock.unlock() }; return _state }
    func activateTestWindow() async -> Bool { activateNow() }
    private func activateNow() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if _activateMakesReady, _state == .inactive {
            _state = .ready(captureArea: CGRect(x: 100, y: 100, width: 400, height: 300))
        }
        return _activateMakesReady
    }
}

/// Posts nothing; hands each event back as a captured event, like the real Test Window would.
final class LoopbackSink: DiagnosticEventSink, @unchecked Sendable {
    private let lock = NSLock()
    private var _requests: [DiagnosticEventRequest] = []
    private var _captured: [CapturedEvent] = []
    /// Drop every n-th event (0 = never).
    var dropEvery = 0
    var failEvery = 0
    var stripTags = false
    var onCapture: (@Sendable (CapturedEvent) -> Void)?

    struct Failure: Error, LocalizedError {
        var errorDescription: String? { "The event could not be created." }
    }

    var requests: [DiagnosticEventRequest] { lock.lock(); defer { lock.unlock() }; return _requests }
    var captured: [CapturedEvent] { lock.lock(); defer { lock.unlock() }; return _captured }

    var obstructEvery = 0

    func post(_ request: DiagnosticEventRequest) throws {
        if obstructEvery > 0, request.sequence % obstructEvery == 0 { throw DiagnosticsError.obstructed }
        if failEvery > 0, request.sequence % failEvery == 0 { throw Failure() }
        lock.lock(); _requests.append(request); lock.unlock()
        if dropEvery > 0, request.sequence % dropEvery == 0 { return }
        let event = CapturedEvent(kind: request.kind, timestamp: DiagnosticTime.now().addingTimeInterval(0.002),
                                  tag: stripTags ? 0 : request.tag, detail: "\(request.kind.rawValue)")
        lock.lock(); _captured.append(event); lock.unlock()
        onCapture?(event)
    }
}

private func generatedEvent(_ session: UUID, _ sequence: Int, _ kind: DiagnosticEventKind = .mouseMove,
                            at time: Date, status: GeneratedEventStatus = .posted) -> GeneratedEventRecord {
    GeneratedEventRecord(sessionID: session, sequence: sequence, kind: kind, timestamp: time, target: "T", status: status)
}

private func receivedEvent(_ session: UUID, _ sequence: Int?, _ kind: DiagnosticEventKind = .mouseMove,
                           at time: Date) -> ReceivedEventRecord {
    ReceivedEventRecord(sessionID: session, kind: kind, timestamp: time, sequence: sequence,
                        source: sequence == nil ? .untagged : .taggedSynthetic, detail: "")
}

/// Collects captured events into the received log, as the Test Window and `DiagnosticsModel` do.
private final class ReceivedCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [ReceivedEventRecord] = []
    let repository: DiagnosticsRepository
    weak var engine: DiagnosticsEngine?

    init(repository: DiagnosticsRepository) { self.repository = repository }

    func capture(_ event: CapturedEvent) {
        guard let session = engine?.activeSessionID else { return }
        let record = ReceivedEventRecord(sessionID: session, kind: event.kind, timestamp: event.timestamp,
                                         sequence: event.sequence,
                                         source: event.sequence == nil ? .untagged : .taggedSynthetic,
                                         detail: event.detail)
        lock.lock(); events.append(record); lock.unlock()
    }

    func flush() throws {
        lock.lock(); let batch = events; events = []; lock.unlock()
        try repository.recordReceived(batch)
    }
}

// MARK: - Pure logic

@Suite("Diagnostics models")
struct DiagnosticsModelTests {
    @Test(arguments: [1, 2, 4_000_000, Int(UInt32.max)])
    func tagRoundTrip(sequence: Int) {
        #expect(DiagnosticTag.decode(DiagnosticTag.encode(sequence)) == sequence)
    }

    @Test func foreignTagsAreNotDecoded() {
        #expect(DiagnosticTag.decode(0) == nil)
        #expect(DiagnosticTag.decode(SyntheticEventMarker.userData) == nil, "automation events are not diagnostics")
        #expect(CapturedEvent(kind: .keyboard, timestamp: Date(), tag: 0, detail: "").sequence == nil)
    }

    @Test func planValidationAndClamping() {
        #expect(DiagnosticPlan().validationIssues.isEmpty)
        #expect(DiagnosticPlan(kinds: []).validationIssues == ["Select at least one event type."])
        #expect(!DiagnosticPlan(eventsPerSecond: 500).validationIssues.isEmpty)
        let clamped = DiagnosticPlan(duration: 1, eventsPerSecond: 500, settleTime: 9).clamped()
        #expect(clamped.duration == 5)
        #expect(clamped.eventsPerSecond == 60)
        #expect(clamped.settleTime == 5)
        #expect(DiagnosticPlan(kinds: [.keyboard, .mouseMove]).orderedKinds == [.mouseMove, .keyboard])
        #expect(DiagnosticPlan(duration: 20, eventsPerSecond: 10).expectedEventCount == 200)
    }

    @Test func eventTimestampsHaveMilliseconds() {
        let utc = TimeZone(identifier: "UTC")!
        let date = Date(timeIntervalSince1970: 1_796_558_607.512_9)
        #expect(Formatting.eventTime(date, timeZone: utc) == "12:03:27.512")
        #expect(Formatting.eventDateTime(date, timeZone: utc) == "2026-12-06 12:03:27.512")
        #expect(Formatting.milliseconds(nil) == "n/a")
        #expect(Formatting.milliseconds(3.456) == "3.46 ms")
        #expect(Formatting.milliseconds(12.34) == "12.3 ms")
        #expect(Formatting.percent(0.985) == "98.5%")
        #expect(Formatting.percent(nil) == "n/a")
    }
}

@Suite("Diagnostics aggregator")
struct DiagnosticsAggregatorTests {
    let session = UUID()
    let start = Date(timeIntervalSince1970: 1_000_000)

    @Test func matchesByTagAndMeasuresLatency() throws {
        let generated = (1...4).map { generatedEvent(session, $0, at: start.addingTimeInterval(Double($0) * 0.1)) }
        let received = [
            receivedEvent(session, 1, at: start.addingTimeInterval(0.102)),
            receivedEvent(session, 2, at: start.addingTimeInterval(0.204)),
            receivedEvent(session, 3, at: start.addingTimeInterval(0.306)),
        ]
        let report = DiagnosticsAggregator.report(generated: generated, received: received, sessionStart: start)
        #expect(report.posted == 4)
        #expect(report.delivered == 3)
        #expect(report.deliveredByTag == 3)
        #expect(report.missing == 1)
        #expect(report.inFlight == 0)
        #expect(report.deliveryRate == 0.75)
        let mean = try #require(report.meanLatencyMs)
        #expect(abs(mean - 4) < 0.01)
        #expect(abs(try #require(report.minLatencyMs) - 2) < 0.01)
        #expect(abs(try #require(report.maxLatencyMs) - 6) < 0.01)
        #expect(abs(try #require(report.medianLatencyMs) - 4) < 0.01)
        #expect(report.latencySamples.map(\.sequence) == [1, 2, 3])
    }

    @Test func rejectedFailedDuplicatesAndIndependentInput() {
        let generated = [
            generatedEvent(session, 1, at: start),
            generatedEvent(session, 2, .keyboard, at: start, status: .rejected),
            generatedEvent(session, 3, .scroll, at: start, status: .failed),
        ]
        let received = [
            receivedEvent(session, 1, at: start.addingTimeInterval(0.01)),
            receivedEvent(session, 1, at: start.addingTimeInterval(0.02)),
            receivedEvent(session, 99, at: start.addingTimeInterval(0.02)),
            receivedEvent(session, nil, .mouseClick, at: start.addingTimeInterval(0.03)),
        ]
        let report = DiagnosticsAggregator.report(generated: generated, received: received, sessionStart: start)
        #expect(report.generated == 3)
        #expect(report.posted == 1)
        #expect(report.rejected == 1)
        #expect(report.failed == 1)
        #expect(report.delivered == 1)
        #expect(report.duplicates == 2)
        #expect(report.independentInput == 1)
        #expect(report.missing == 0)
        #expect(report.deliveryRate == 1)
        #expect(report.receivedTotal == 4)
    }

    @Test func untaggedEventsAreMatchedInOrderOnlyWithoutTags() {
        let generated = [
            generatedEvent(session, 1, .keyboard, at: start),
            generatedEvent(session, 2, .mouseMove, at: start.addingTimeInterval(0.1)),
            generatedEvent(session, 3, .keyboard, at: start.addingTimeInterval(0.2)),
        ]
        let received = [
            receivedEvent(session, nil, .keyboard, at: start.addingTimeInterval(0.01)),
            receivedEvent(session, nil, .keyboard, at: start.addingTimeInterval(0.21)),
            // Physical input long after anything was generated.
            receivedEvent(session, nil, .mouseMove, at: start.addingTimeInterval(5)),
        ]
        let report = DiagnosticsAggregator.report(generated: generated, received: received, sessionStart: start)
        #expect(report.deliveredByOrder == 2)
        #expect(report.delivered == 2)
        #expect(report.independentInput == 1)
        #expect(report.missing == 1)
    }

    @Test func recentUnmatchedEventsAreInFlightWhileLive() {
        let generated = [generatedEvent(session, 1, at: start), generatedEvent(session, 2, at: start.addingTimeInterval(9.5))]
        let live = DiagnosticsAggregator.report(generated: generated, received: [], sessionStart: start,
                                                now: start.addingTimeInterval(10))
        #expect(live.inFlight == 1)
        #expect(live.missing == 1)
        let ended = DiagnosticsAggregator.report(generated: generated, received: [], sessionStart: start)
        #expect(ended.inFlight == 0)
        #expect(ended.missing == 2)
    }

    @Test func perKindStatsAndTimeline() throws {
        let generated = [
            generatedEvent(session, 1, .mouseMove, at: start.addingTimeInterval(0.1)),
            generatedEvent(session, 2, .keyboard, at: start.addingTimeInterval(1.1)),
            generatedEvent(session, 3, .keyboard, at: start.addingTimeInterval(2.1), status: .rejected),
        ]
        let received = [receivedEvent(session, 2, .keyboard, at: start.addingTimeInterval(1.11))]
        let report = DiagnosticsAggregator.report(generated: generated, received: received, sessionStart: start)
        let keyboard = try #require(report.perKind.first { $0.kind == .keyboard })
        #expect(keyboard.generated == 2)
        #expect(keyboard.posted == 1)
        #expect(keyboard.rejected == 1)
        #expect(keyboard.delivered == 1)
        #expect(keyboard.deliveryRate == 1)
        let move = try #require(report.perKind.first { $0.kind == .mouseMove })
        #expect(move.missing == 1)
        #expect(report.perKind.map(\.kind) == [.mouseMove, .keyboard])
        #expect(report.timeline.map(\.generated) == [1, 1], "only posted events are on the timeline")
        #expect(report.timeline.map(\.received) == [0, 1])
    }

    @Test func emptyReport() {
        let report = DiagnosticsAggregator.report(generated: [], received: [], sessionStart: start)
        #expect(report.deliveryRate == nil)
        #expect(report.meanLatencyMs == nil)
        #expect(report.timeline.isEmpty)
    }
}

// MARK: - Persistence

@Suite("Diagnostics repository")
struct DiagnosticsRepositoryTests {
    @Test func logsAreStoredSeparatelyAndCompared() throws {
        let repository = DiagnosticsRepository(database: try DatabaseLocation.openInMemory())
        let start = Date(timeIntervalSince1970: 2_000_000)
        let session = DiagnosticSessionRecord(startedAt: start, plan: DiagnosticPlan(), targetName: "Test Window")
        try repository.sessionStarted(session)
        try repository.recordGenerated(generatedEvent(session.id, 1, at: start.addingTimeInterval(0.1)))
        try repository.recordGenerated(generatedEvent(session.id, 2, .scroll, at: start.addingTimeInterval(0.2)))
        try repository.recordGenerated(generatedEvent(session.id, 3, .keyboard, at: start.addingTimeInterval(0.3),
                                                      status: .rejected))
        try repository.recordReceived([
            receivedEvent(session.id, 1, at: start.addingTimeInterval(0.105)),
            receivedEvent(session.id, nil, .mouseClick, at: start.addingTimeInterval(0.4)),
        ])
        try repository.sessionFinished(id: session.id, endedAt: start.addingTimeInterval(5), outcome: .completed,
                                       errorMessage: nil)
        try repository.sessionFinished(id: session.id, endedAt: start.addingTimeInterval(9), outcome: .error,
                                       errorMessage: "ignored")

        #expect(try repository.generated(sessionID: session.id).count == 3)
        let received = try repository.received(sessionID: session.id)
        #expect(received.map(\.sequence) == [1, nil])
        #expect(received.map(\.source) == [.taggedSynthetic, .untagged])

        let summary = try #require(try repository.sessions().first)
        #expect(summary.session.outcome == .completed, "only the first finish is recorded")
        #expect(summary.session.duration == 5)
        #expect(summary.generated == 3)
        #expect(summary.posted == 2)
        #expect(summary.rejected == 1)
        #expect(summary.received == 2)
        #expect(summary.delivered == 1)
        #expect(summary.deliveryRate == 0.5)

        let report = try #require(try repository.report(sessionID: session.id))
        #expect(report.delivered == 1)
        #expect(report.missing == 1)
        #expect(report.independentInput == 1)
        #expect(abs((report.meanLatencyMs ?? 0) - 5) < 0.01)

        try repository.deleteSession(id: session.id)
        #expect(try repository.sessions().isEmpty)
        #expect(try repository.generated(sessionID: session.id).isEmpty, "events are deleted with their session")
    }

    @Test func recoveryAndPlanPersistence() throws {
        let database = try DatabaseLocation.openInMemory()
        let repository = DiagnosticsRepository(database: database)
        let start = Date(timeIntervalSince1970: 3_000_000)
        let open = DiagnosticSessionRecord(startedAt: start, plan: DiagnosticPlan(), targetName: "T")
        try repository.sessionStarted(open)
        try repository.recordGenerated(generatedEvent(open.id, 1, at: start.addingTimeInterval(2)))
        #expect(try repository.recoverUnfinished() == 1)
        let recovered = try #require(try repository.session(id: open.id))
        #expect(recovered.outcome == .crashRecovered)
        #expect(recovered.endedAt == start.addingTimeInterval(2))
        #expect(try repository.recoverUnfinished() == 0)

        #expect(repository.loadPlan() == DiagnosticPlan())
        let plan = DiagnosticPlan(duration: 30, eventsPerSecond: 25, kinds: [.keyboard, .scroll], settleTime: 2)
        try repository.savePlan(plan)
        #expect(DiagnosticsRepository(database: database).loadPlan() == plan)

        try repository.clearFinished()
        #expect(try repository.sessions().isEmpty)
    }

    @Test func migrationKeepsExistingData() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ml-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let database = try DatabaseLocation.open(at: url)
        #expect(database.userVersion == Migrations.currentVersion)
        #expect(Migrations.currentVersion == 3)
        try ProfileRepository(database: database).seedDefaultsIfEmpty()
        let reopened = try DatabaseLocation.open(at: url)
        #expect(try ProfileRepository(database: reopened).all().count == 2)
    }
}

// MARK: - Engine

@Suite("Diagnostics engine", .serialized)
struct DiagnosticsEngineTests {
    let window = FakeTestWindow()
    let sink = LoopbackSink()
    let repository: DiagnosticsRepository
    private let collector: ReceivedCollector
    let engine: DiagnosticsEngine

    init() throws {
        repository = DiagnosticsRepository(database: try DatabaseLocation.openInMemory())
        collector = ReceivedCollector(repository: repository)
        engine = DiagnosticsEngine(probe: window, sink: sink, clock: FastClock(factor: 20), recorder: repository,
                                   inactiveGracePeriod: 1)
        collector.engine = engine
        let collector = self.collector
        sink.onCapture = { collector.capture($0) }
    }

    private func run(_ plan: DiagnosticPlan) async throws -> (UUID, DiagnosticsReport, DiagnosticSessionRecord) {
        let id = try await engine.start(plan: plan)
        await engine.waitUntilIdle()
        try collector.flush()
        let report = try #require(try repository.report(sessionID: id))
        let session = try #require(try repository.session(id: id))
        return (id, report, session)
    }

    @Test func generatesEveryKindAndEveryEventIsDelivered() async throws {
        let (_, report, session) = try await run(DiagnosticPlan(duration: 5, eventsPerSecond: 20, settleTime: 0.5))
        #expect(session.outcome == .completed)
        #expect(session.endedAt != nil)
        #expect(report.posted >= 80 && report.posted <= 101)
        #expect(Set(sink.requests.map(\.kind)) == Set(DiagnosticEventKind.allCases))
        #expect(sink.requests.map(\.sequence) == Array(1...sink.requests.count))
        #expect(report.delivered == report.posted)
        #expect(report.deliveryRate == 1)
        #expect(report.missing == 0)
        #expect(report.meanLatencyMs != nil)
        // Events stay inside the capture area.
        #expect(sink.requests.allSatisfy { (100...500).contains($0.x) && (100...400).contains($0.y) })
        let snapshot = await engine.currentSnapshot
        #expect(snapshot.phase == .idle)
        #expect(snapshot.lastOutcome == .completed)
        #expect(engine.activeSessionID == nil)
    }

    @Test func droppedEventsAreReportedMissing() async throws {
        sink.dropEvery = 4
        let (_, report, _) = try await run(DiagnosticPlan(duration: 5, eventsPerSecond: 20, kinds: [.keyboard],
                                                          settleTime: 0))
        #expect(report.missing == report.posted / 4)
        #expect(report.delivered == report.posted - report.missing)
    }

    @Test func failingSinkIsRecordedAsFailed() async throws {
        sink.failEvery = 3
        let (_, report, session) = try await run(DiagnosticPlan(duration: 5, eventsPerSecond: 12, settleTime: 0))
        #expect(session.outcome == .completed)
        #expect(report.failed == report.generated / 3)
        #expect(report.posted + report.failed == report.generated)
        let failed = try repository.generated(sessionID: session.id).filter { $0.status == .failed }
        #expect(failed.allSatisfy { $0.errorMessage == "The event could not be created." })
    }

    @Test func obstructedEventsAreRejectedNotFailed() async throws {
        sink.obstructEvery = 2
        let (_, report, _) = try await run(DiagnosticPlan(duration: 5, eventsPerSecond: 10, settleTime: 0))
        #expect(report.rejected == report.generated / 2)
        #expect(report.failed == 0)
        #expect(report.missing == 0)
    }

    @Test func inactiveWindowRejectsEventsThenEnds() async throws {
        let id = try await engine.start(plan: DiagnosticPlan(duration: 60, eventsPerSecond: 20, settleTime: 0))
        try await Task.sleep(nanoseconds: 50_000_000)
        window.set(.inactive)
        await engine.waitUntilIdle()
        let generated = try repository.generated(sessionID: id)
        let rejected = generated.filter { $0.status == .rejected }
        #expect(!rejected.isEmpty)
        #expect(rejected.allSatisfy { $0.errorMessage == "The Test Window was not the active window." })
        #expect(sink.requests.count == generated.filter { $0.status == .posted }.count,
                "nothing is posted while the window is inactive")
        #expect(try repository.session(id: id)?.outcome == .testWindowInactive)
    }

    @Test func closedWindowEndsTheSession() async throws {
        let id = try await engine.start(plan: DiagnosticPlan(duration: 60, eventsPerSecond: 20, settleTime: 0))
        try await Task.sleep(nanoseconds: 30_000_000)
        window.set(.closed)
        await engine.waitUntilIdle()
        #expect(try repository.session(id: id)?.outcome == .testWindowClosed)
        #expect(try repository.generated(sessionID: id).last?.status == .rejected)
    }

    @Test func emergencyStopHaltsImmediately() async throws {
        let id = try await engine.start(plan: DiagnosticPlan(duration: 600, eventsPerSecond: 60, settleTime: 5))
        try await Task.sleep(nanoseconds: 30_000_000)
        engine.emergencyStop()
        let countAtStop = sink.requests.count
        await engine.waitUntilIdle()
        #expect(sink.requests.count <= countAtStop + 1)
        #expect(try repository.session(id: id)?.outcome == .emergencyStop)
        #expect(engine.activeSessionID == nil)
    }

    @Test func userStopEndsEarly() async throws {
        let id = try await engine.start(plan: DiagnosticPlan(duration: 600, eventsPerSecond: 20, settleTime: 0.2))
        try await Task.sleep(nanoseconds: 30_000_000)
        await engine.stop()
        await engine.waitUntilIdle()
        #expect(try repository.session(id: id)?.outcome == .stopped)
    }

    @Test func refusesOverlapsInvalidPlansAndMissingPermission() async throws {
        _ = try await engine.start(plan: DiagnosticPlan(duration: 600, eventsPerSecond: 5))
        await #expect(throws: DiagnosticsError.alreadyRunning) {
            try await engine.start(plan: DiagnosticPlan())
        }
        engine.emergencyStop()
        await engine.waitUntilIdle()

        await #expect(throws: DiagnosticsError.invalidPlan("Select at least one event type.")) {
            try await engine.start(plan: DiagnosticPlan(kinds: []))
        }
        window.setPermission(false)
        await #expect(throws: DiagnosticsError.permissionDenied) {
            try await engine.start(plan: DiagnosticPlan())
        }
        window.setPermission(true)
        window.set(.closed)
        await #expect(throws: DiagnosticsError.testWindowUnavailable) {
            try await engine.start(plan: DiagnosticPlan())
        }
        #expect(try repository.sessions().count == 1)
    }

    @Test func inactiveWindowIsActivatedBeforeStarting() async throws {
        window.set(.inactive)
        let id = try await engine.start(plan: DiagnosticPlan(duration: 5, eventsPerSecond: 5, settleTime: 0))
        await engine.waitUntilIdle()
        #expect(try repository.session(id: id)?.outcome == .completed)

        window.set(.inactive)
        window.setActivateMakesReady(false)
        await #expect(throws: DiagnosticsError.testWindowUnavailable) {
            try await engine.start(plan: DiagnosticPlan())
        }
    }
}

// MARK: - View models

@MainActor
@Suite("Diagnostics model", .serialized)
struct DiagnosticsViewModelTests {
    let window = FakeTestWindow()
    let sink = LoopbackSink()
    let database: SQLiteDatabase

    init() throws {
        database = try DatabaseLocation.openInMemory()
    }

    private func makeAppModel() -> AppModel {
        let environment = FakeEnvironment()
        let model = AppModel(dependencies: AppDependencies(
            database: database, environment: environment, sink: RecordingSink(environment: environment),
            clock: FastClock(factor: 20), diagnosticProbe: window, diagnosticSink: sink))
        model.bootstrap()
        let diagnostics = model.diagnostics
        sink.onCapture = { event in Task { @MainActor in diagnostics.receive(event) } }
        return model
    }

    @Test func fullSessionThroughTheModel() async throws {
        let app = makeAppModel()
        let model = app.diagnostics
        #expect(model.startBlocker == "Accept the authorised-use notice first.")
        app.acceptUsagePolicy()
        #expect(model.startBlocker == nil)
        model.plan = DiagnosticPlan(duration: 5, eventsPerSecond: 20, kinds: [.mouseMove, .keyboard], settleTime: 1)

        await model.start()
        #expect(model.errorMessage == nil)
        #expect(model.isActive || model.snapshot.phase == .idle)
        #expect(app.startBlocker == "A diagnostics session is running.")
        #expect(app.isAnythingActive)
        await model.engine.waitUntilIdle()
        let done = await eventually { await MainActor.run { !model.isActive && !model.sessions.isEmpty } }
        #expect(done)

        let summary = try #require(model.sessions.first)
        #expect(summary.session.outcome == .completed)
        #expect(summary.posted > 0)
        #expect(summary.delivered == summary.posted)
        #expect(model.selectedSessionID == summary.id)
        let report = try #require(model.selectedReport)
        #expect(report.deliveryRate == 1)
        #expect(model.receivedTotal == summary.received)
        #expect(model.receivedCounts[.keyboard] ?? 0 > 0)
        #expect(model.receivedCounts[.scroll] == nil)
        #expect(!model.recentReceived.isEmpty)

        // The plan persists.
        let reopened = DiagnosticsRepository(database: database).loadPlan()
        #expect(reopened.kinds == [.mouseMove, .keyboard])
    }

    @Test func eventsOutsideASessionAreShownButNotStored() throws {
        let app = makeAppModel()
        let model = app.diagnostics
        model.receive(CapturedEvent(kind: .mouseClick, timestamp: Date(), tag: 0, detail: "Left click"))
        model.flushReceived()
        #expect(model.receivedTotal == 1)
        #expect(model.recentReceived.first?.source == .untagged)
        let count = try database.query("SELECT COUNT(*) AS n FROM diag_received;").first?.int("n")
        #expect(count == 0)
        model.resetCounters()
        #expect(model.receivedTotal == 0)
    }

    @Test func automationAndDiagnosticsAreMutuallyExclusive() async throws {
        let app = makeAppModel()
        app.acceptUsagePolicy()
        app.selectedTarget = testTarget
        await app.startAutomation()
        #expect(app.isAutomationActive)
        #expect(app.diagnostics.startBlocker == "Stop automation before running diagnostics.")
        await app.diagnostics.start()
        #expect(app.diagnostics.errorMessage == "Stop automation before running diagnostics.")
        #expect(sink.requests.isEmpty)
        app.emergencyStop()
        await app.engine.waitUntilIdle()
    }

    @Test func globalEmergencyStopStopsDiagnostics() async throws {
        let app = makeAppModel()
        app.acceptUsagePolicy()
        app.diagnostics.plan = DiagnosticPlan(duration: 600, eventsPerSecond: 30, settleTime: 5)
        await app.diagnostics.start()
        let sink = self.sink
        #expect(await eventually { sink.requests.count > 2 })

        app.emergencyStop()
        let countAtStop = sink.requests.count
        await app.diagnostics.engine.waitUntilIdle()
        #expect(sink.requests.count <= countAtStop + 1)
        let stopped = await eventually { await MainActor.run { !app.diagnostics.isActive } }
        #expect(stopped)
        #expect(app.diagnostics.sessions.first?.session.outcome == .emergencyStop)
    }

    @Test func shutdownRecordsTheSessionAsInterrupted() async throws {
        let app = makeAppModel()
        app.acceptUsagePolicy()
        app.diagnostics.plan = DiagnosticPlan(duration: 600, eventsPerSecond: 30)
        await app.diagnostics.start()
        let sink = self.sink
        #expect(await eventually { sink.requests.count > 2 })
        app.shutdown()
        let session = try #require(try app.diagnostics.repository.sessions().first)
        #expect(session.session.outcome == .appTerminated)
        await app.diagnostics.engine.waitUntilIdle()
        #expect(try app.diagnostics.repository.sessions().first?.session.outcome == .appTerminated)
    }

    @Test func crashedSessionsAreRecoveredAtLaunch() throws {
        let repository = DiagnosticsRepository(database: database)
        try repository.sessionStarted(DiagnosticSessionRecord(startedAt: Date(), plan: DiagnosticPlan(), targetName: "T"))
        let app = makeAppModel()
        #expect(app.diagnostics.recoveredSessionCount == 1)
        #expect(app.diagnostics.sessions.first?.session.outcome == .crashRecovered)
    }
}
