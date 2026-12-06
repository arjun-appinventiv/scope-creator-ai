import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Testing
@testable import MotionLabCore

private func posted(_ session: UUID, _ sequence: Int, _ kind: DiagnosticEventKind = .mouseMove, at time: Date,
                    dispatchedAfter: TimeInterval? = nil) -> GeneratedEventRecord {
    GeneratedEventRecord(sessionID: session, sequence: sequence, kind: kind, timestamp: time, target: "T",
                         status: .posted, dispatchedAt: dispatchedAfter.map { time.addingTimeInterval($0) })
}

private func received(_ session: UUID, _ sequence: Int?, _ kind: DiagnosticEventKind = .mouseMove,
                      at time: Date) -> ReceivedEventRecord {
    ReceivedEventRecord(sessionID: session, kind: kind, timestamp: time, sequence: sequence,
                        source: sequence == nil ? .untagged : .taggedSynthetic, detail: "")
}

// MARK: - Schema

@Suite("Diagnostics schema v3")
struct DiagnosticsSchemaTests {
    /// Builds a database exactly as version 2 left it, with profiles, automation history and a
    /// diagnostics session, then migrates it.
    @Test func upgradeFromVersion2KeepsEverything() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ml-v2-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let sessionID = UUID()
        let automationID = UUID()
        do {
            let old = try SQLiteDatabase(path: url.path)
            try old.execute(try #require(Migrations.steps[1]))
            try old.execute(try #require(Migrations.steps[2]))
            try old.setUserVersion(2)
            try ProfileRepository(database: old).seedDefaultsIfEmpty()
            try old.run("""
                INSERT INTO sessions (id, profile_name, target_name, started_at, ended_at, duration, end_reason)
                VALUES (?, 'Old profile', 'Old target', 100, 160, 60, 'completed');
                """, [SQLiteValue(automationID)])
            try old.run("INSERT INTO session_log (session_id, timestamp, level, message) VALUES (?, 101, 'info', 'hi');",
                        [SQLiteValue(automationID)])
            try old.run("""
                INSERT INTO diag_sessions (id, started_at, ended_at, outcome, plan, target_name)
                VALUES (?, 1000, 1010, 'completed', '{}', 'Test Window');
                """, [SQLiteValue(sessionID)])
            try old.run("""
                INSERT INTO diag_generated (session_id, sequence, kind, timestamp, source, target, status)
                VALUES (?, 1, 'keyboard', 1000.5, 'MotionLab', 'Test Window', 'posted'),
                       (?, 2, 'keyboard', 1000.6, 'MotionLab', 'Test Window', 'rejected');
                """, [SQLiteValue(sessionID), SQLiteValue(sessionID)])
            try old.run("""
                INSERT INTO diag_received (session_id, kind, timestamp, sequence, source, detail)
                VALUES (?, 'keyboard', 1000.504, 1, 'taggedSynthetic', 'a');
                """, [SQLiteValue(sessionID)])
            #expect(old.userVersion == 2)
        }

        let database = try DatabaseLocation.open(at: url)
        #expect(database.userVersion == 3)
        #expect(try ProfileRepository(database: database).all().count == 2, "profiles are preserved")
        let history = HistoryRepository(database: database)
        #expect(try history.sessions().map(\.id) == [automationID], "automation history is preserved")
        #expect(try history.logEntries(sessionID: automationID).count == 1)

        let repository = DiagnosticsRepository(database: database)
        let generated = try repository.generated(sessionID: sessionID)
        #expect(generated.count == 2)
        #expect(generated.allSatisfy { $0.dispatchedAt == nil && $0.reason == nil }, "old rows read with NULL columns")
        #expect(try repository.sessionEvents(sessionID: sessionID).isEmpty)
        let report = try #require(try repository.report(sessionID: sessionID))
        #expect(report.delivered == 1)
        #expect(report.rejected == 1)
        #expect(report.reasons.isEmpty, "a rejected row without a reason is not attributed")
        #expect(abs((report.meanLatencyMs ?? 0) - 4) < 0.01)
        #expect(report.meanDeliveryLatencyMs == nil && report.meanDispatchLatencyMs == nil)

        // Migrating again does nothing.
        try Migrations.migrate(database)
        #expect(try repository.generated(sessionID: sessionID).count == 2)
    }

    @Test func newColumnsAndSessionEventsRoundTrip() throws {
        let repository = DiagnosticsRepository(database: try DatabaseLocation.openInMemory())
        let start = Date(timeIntervalSince1970: 5_000_000)
        let session = DiagnosticSessionRecord(startedAt: start, plan: DiagnosticPlan(), targetName: "T")
        try repository.sessionStarted(session)
        try repository.recordGenerated(posted(session.id, 1, at: start.addingTimeInterval(0.1), dispatchedAfter: 0.0004))
        try repository.recordGenerated(GeneratedEventRecord(sessionID: session.id, sequence: 2, kind: .scroll,
                                                            timestamp: start.addingTimeInterval(0.2), target: "T",
                                                            status: .rejected, reason: .obstructed))
        try repository.recordSessionEvent(DiagnosticSessionEvent(sessionID: session.id,
                                                                 timestamp: start.addingTimeInterval(0.3),
                                                                 kind: .focusLost, detail: "x"))
        let generated = try repository.generated(sessionID: session.id)
        let dispatched = try #require(generated[0].dispatchedAt)
        #expect(abs(dispatched.timeIntervalSince(generated[0].timestamp) - 0.0004) < 1e-6,
                "sub-millisecond resolution survives storage")
        #expect(generated[1].reason == .obstructed)
        let events = try repository.sessionEvents(sessionID: session.id)
        #expect(events.map(\.kind) == [.focusLost])

        try repository.deleteSession(id: session.id)
        #expect(try repository.sessionEvents(sessionID: session.id).isEmpty, "events are deleted with their session")
    }
}

// MARK: - Timing and aggregation

@Suite("Diagnostics analytics")
struct DiagnosticsAnalyticsTests {
    let session = UUID()
    let start = Date(timeIntervalSince1970: 4_000_000)

    @Test func diagnosticTimeIsMonotonicAndFine() {
        var previous = DiagnosticTime.now()
        var smallestStep = Double.infinity
        for _ in 0..<10_000 {
            let next = DiagnosticTime.now()
            #expect(next >= previous)
            let step = next.timeIntervalSince(previous)
            if step > 0 { smallestStep = min(smallestStep, step) }
            previous = next
        }
        #expect(smallestStep < 0.001, "resolution is finer than a millisecond")
        #expect(abs(DiagnosticTime.now().timeIntervalSince(Date())) < 5, "reads as a normal date")
    }

    @Test func latencyIsSplitIntoDispatchAndDelivery() throws {
        let generated = (1...20).map {
            posted(session, $0, at: start.addingTimeInterval(Double($0) * 0.1), dispatchedAfter: 0.001)
        }
        // Delivery takes 2 ms for 19 events and 22 ms for the last one.
        let receivedEvents = (1...20).map {
            received(session, $0, at: start.addingTimeInterval(Double($0) * 0.1 + 0.001 + ($0 == 20 ? 0.022 : 0.002)))
        }
        let report = DiagnosticsAggregator.report(generated: generated, received: receivedEvents, sessionStart: start)
        #expect(abs((report.meanDispatchLatencyMs ?? 0) - 1) < 0.01)
        #expect(abs((report.p95DispatchLatencyMs ?? 0) - 1) < 0.01)
        #expect(abs((report.meanDeliveryLatencyMs ?? 0) - 3) < 0.01)
        #expect(abs((report.p95DeliveryLatencyMs ?? 0) - 2) < 0.01, "nearest-rank p95 of 20 values is the 19th")
        #expect(abs((report.meanLatencyMs ?? 0) - 4) < 0.01)
        #expect(abs((report.recentMeanLatencyMs ?? 0) - 4) < 0.01)
        let sample = try #require(report.latencySamples.last)
        #expect(abs((sample.dispatchLatencyMs ?? 0) - 1) < 0.01)
        #expect(abs((sample.deliveryLatencyMs ?? 0) - 22) < 0.01)
        #expect(abs(sample.latencyMs - 23) < 0.01)
    }

    @Test func recentLatencyCoversOnlyTheLastSamples() {
        let count = DiagnosticsAggregator.recentSampleCount + 50
        let generated = (1...count).map { posted(session, $0, at: start.addingTimeInterval(Double($0) * 0.05)) }
        // The first 50 take 10 ms, the rest 2 ms.
        let receivedEvents = (1...count).map {
            received(session, $0, at: start.addingTimeInterval(Double($0) * 0.05 + ($0 <= 50 ? 0.010 : 0.002)))
        }
        let report = DiagnosticsAggregator.report(generated: generated, received: receivedEvents, sessionStart: start)
        #expect(abs((report.recentMeanLatencyMs ?? 0) - 2) < 0.01)
        #expect(abs((report.recentP95LatencyMs ?? 0) - 2) < 0.01)
        #expect(abs((report.meanLatencyMs ?? 0) - 6) < 0.01)
    }

    @Test func perKindStatsAreClassifiedSeparately() throws {
        var generated: [GeneratedEventRecord] = []
        var receivedEvents: [ReceivedEventRecord] = []
        let latencies: [DiagnosticEventKind: Double] = [.mouseMove: 0.001, .mouseClick: 0.003, .scroll: 0.005,
                                                        .keyboard: 0.007]
        var sequence = 0
        for kind in DiagnosticEventKind.allCases {
            for _ in 0..<10 {
                sequence += 1
                let time = start.addingTimeInterval(Double(sequence) * 0.01)
                generated.append(posted(session, sequence, kind, at: time, dispatchedAfter: 0.0005))
                if kind == .scroll && sequence % 10 == 0 { continue } // one scroll lost
                receivedEvents.append(received(session, sequence, kind, at: time.addingTimeInterval(latencies[kind]!)))
            }
        }
        let report = DiagnosticsAggregator.report(generated: generated, received: receivedEvents, sessionStart: start)
        #expect(report.perKind.map(\.kind) == DiagnosticEventKind.allCases)
        for stats in report.perKind {
            #expect(stats.generated == 10)
            #expect(stats.posted == 10)
            let expected = latencies[stats.kind]! * 1000
            #expect(abs((stats.meanLatencyMs ?? 0) - expected) < 0.01)
            #expect(abs((stats.p95LatencyMs ?? 0) - expected) < 0.01)
            #expect(abs((stats.meanDeliveryLatencyMs ?? 0) - (expected - 0.5)) < 0.01)
            #expect(abs((stats.p95DeliveryLatencyMs ?? 0) - (expected - 0.5)) < 0.01)
        }
        let scroll = try #require(report.perKind.first { $0.kind == .scroll })
        #expect(scroll.missing == 1)
        #expect(scroll.deliveryRate == 0.9)
        #expect(report.perKind.first { $0.kind == .keyboard }?.deliveryRate == 1)
    }

    @Test func missingRejectedDuplicatedAndReasons() {
        let generated = [
            posted(session, 1, at: start),
            posted(session, 2, at: start),
            GeneratedEventRecord(sessionID: session, sequence: 3, kind: .scroll, timestamp: start, target: "T",
                                 status: .rejected, reason: .obstructed),
            GeneratedEventRecord(sessionID: session, sequence: 4, kind: .scroll, timestamp: start, target: "T",
                                 status: .rejected, reason: .windowInactive),
            GeneratedEventRecord(sessionID: session, sequence: 5, kind: .scroll, timestamp: start, target: "T",
                                 status: .rejected, reason: .obstructed),
            GeneratedEventRecord(sessionID: session, sequence: 6, kind: .keyboard, timestamp: start, target: "T",
                                 status: .failed),
            GeneratedEventRecord(sessionID: session, sequence: 7, kind: .keyboard, timestamp: start, target: "T",
                                 status: .rejected, reason: .permissionDenied),
        ]
        let receivedEvents = [
            received(session, 1, at: start.addingTimeInterval(0.002)),
            received(session, 1, at: start.addingTimeInterval(0.003)),
            received(session, 3, at: start.addingTimeInterval(0.003)), // tag of a rejected event
        ]
        let report = DiagnosticsAggregator.report(generated: generated, received: receivedEvents, sessionStart: start)
        #expect(report.delivered == 1)
        #expect(report.missing == 1)
        #expect(report.rejected == 4)
        #expect(report.failed == 1)
        #expect(report.duplicates == 2)
        #expect(report.reasons == [.obstructed: 2, .windowInactive: 1, .permissionDenied: 1, .postFailed: 1])
    }

    @Test func sessionEventsAreCounted() {
        let events: [DiagnosticSessionEvent] = [
            .init(sessionID: session, timestamp: start.addingTimeInterval(2), kind: .focusRegained, detail: ""),
            .init(sessionID: session, timestamp: start.addingTimeInterval(1), kind: .focusLost, detail: ""),
            .init(sessionID: session, timestamp: start.addingTimeInterval(3), kind: .permissionLost, detail: ""),
            .init(sessionID: session, timestamp: start.addingTimeInterval(4), kind: .windowClosed, detail: ""),
        ]
        let report = DiagnosticsAggregator.report(generated: [], received: [], sessionEvents: events,
                                                  sessionStart: start)
        #expect(report.sessionEvents.map(\.kind) == [.focusLost, .focusRegained, .permissionLost, .windowClosed])
        #expect(report.focusChanges == 3, "closing the window takes focus away too")
        #expect(report.permissionFailures == 1)
    }

    @Test func latencyStats() throws {
        #expect(LatencyStats([]) == nil)
        let stats = try #require(LatencyStats((1...100).map(Double.init)))
        #expect(stats.count == 100)
        #expect(stats.mean == 50.5)
        #expect(stats.median == 50)
        #expect(stats.p95 == 95)
        #expect(stats.min == 1 && stats.max == 100)
    }
}

// MARK: - Live metrics

@Suite("Diagnostics live metrics")
struct DiagnosticsLiveMetricsTests {
    @Test func rateTrackerUsesASlidingWindow() {
        var tracker = LiveRateTracker(window: 3)
        #expect(tracker.rates == LiveRateTracker.Rates(), "zero before two samples")
        tracker.record(.init(), at: 0)
        #expect(tracker.rates.generated == 0)
        for second in 1...10 {
            tracker.record(.init(generated: second * 20, dispatched: second * 18, received: second * 17,
                                 failures: second * 2, receivedByKind: [.keyboard: second * 17],
                                 dispatchedByKind: [.keyboard: second * 18]),
                           at: TimeInterval(second))
        }
        let rates = tracker.rates
        #expect(abs(rates.generated - 20) < 1e-9)
        #expect(abs(rates.dispatched - 18) < 1e-9)
        #expect(abs(rates.received - 17) < 1e-9)
        #expect(abs(rates.failures - 2) < 1e-9)
        #expect(abs((rates.receivedByKind[.keyboard] ?? 0) - 17) < 1e-9)
        #expect(rates.receivedByKind[.scroll] == 0)

        // Generation stops: the rate falls to zero once the window has passed.
        for second in 11...14 {
            tracker.record(.init(generated: 200, dispatched: 180, received: 170, failures: 20), at: TimeInterval(second))
        }
        #expect(tracker.rates.generated == 0)
        tracker.reset()
        #expect(tracker.rates == LiveRateTracker.Rates())
    }

    @Test func rateTrackerNeverReportsNegativeRates() {
        var tracker = LiveRateTracker(window: 3)
        tracker.record(.init(received: 10), at: 0)
        tracker.record(.init(received: 0), at: 1) // counters reset mid-window
        #expect(tracker.rates.received == 0)
    }

    @Test func monitorEntriesDescribeEachEvent() {
        let session = UUID()
        let now = Date()
        let ok = LiveMonitorEntry.generated(GeneratedEventRecord(sessionID: session, sequence: 1, kind: .scroll,
                                                                 timestamp: now, target: "T", status: .posted))
        #expect(ok.status == "dispatched" && !ok.isProblem && ok.direction == .generated)
        let rejected = LiveMonitorEntry.generated(GeneratedEventRecord(sessionID: session, sequence: 2, kind: .scroll,
                                                                       timestamp: now, target: "T", status: .rejected,
                                                                       reason: .obstructed))
        #expect(rejected.status == "rejected: Window covered" && rejected.isProblem)
        let failed = LiveMonitorEntry.generated(GeneratedEventRecord(sessionID: session, sequence: 3, kind: .keyboard,
                                                                     timestamp: now, target: "T", status: .failed,
                                                                     reason: .postFailed))
        #expect(failed.status == "failed: Refused by macOS")
        let tagged = LiveMonitorEntry.received(ReceivedEventRecord(id: 7, sessionID: session, kind: .keyboard,
                                                                   timestamp: now, sequence: 3,
                                                                   source: .taggedSynthetic, detail: ""))
        #expect(tagged.status == "tagged" && tagged.direction == .received && tagged.sequence == 3)
        #expect(Set([ok.id, rejected.id, failed.id, tagged.id]).count == 4)
    }
}

// MARK: - Engine

@Suite("Diagnostics engine analytics", .serialized)
struct DiagnosticsEngineAnalyticsTests {
    let window = FakeTestWindow()
    let sink = LoopbackSink()
    let repository: DiagnosticsRepository

    init() throws {
        repository = DiagnosticsRepository(database: try DatabaseLocation.openInMemory())
    }

    private func makeEngine(grace: TimeInterval = 1) -> DiagnosticsEngine {
        DiagnosticsEngine(probe: window, sink: sink, clock: FastClock(factor: 20), recorder: repository,
                          inactiveGracePeriod: grace)
    }

    @Test func everyGeneratedEventHasTimestampsAndOutcome() async throws {
        sink.obstructEvery = 5
        sink.failEvery = 7
        let engine = makeEngine()
        let id = try await engine.start(plan: DiagnosticPlan(duration: 5, eventsPerSecond: 20, settleTime: 0))
        await engine.waitUntilIdle()
        let generated = try repository.generated(sessionID: id)
        #expect(!generated.isEmpty)
        for event in generated {
            switch event.status {
            case .posted:
                let dispatched = try #require(event.dispatchedAt)
                #expect(dispatched >= event.timestamp)
                #expect(event.reason == nil)
            case .rejected:
                #expect(event.dispatchedAt == nil)
                #expect(event.reason == .obstructed)
            case .failed:
                #expect(event.dispatchedAt == nil)
                #expect(event.reason == .postFailed)
            }
        }
        #expect(generated.map(\.timestamp) == generated.map(\.timestamp).sorted(), "timestamps never go backwards")

        let snapshot = await engine.currentSnapshot
        #expect(snapshot.generatedByKind.values.reduce(0, +) == generated.count)
        #expect(snapshot.dispatchedByKind.values.reduce(0, +) == generated.filter { $0.status == .posted }.count)
        #expect(snapshot.recentGenerated.count == min(generated.count, DiagnosticsSnapshot.recentLimit))
        #expect(snapshot.recentGenerated.last?.sequence == generated.last?.sequence)
        let report = try #require(try repository.report(sessionID: id))
        #expect(report.reasons[.obstructed] == report.rejected)
        #expect(report.reasons[.postFailed] == report.failed)
    }

    @Test func focusLossAndRecoveryAreRecorded() async throws {
        let engine = makeEngine(grace: 600)
        let id = try await engine.start(plan: DiagnosticPlan(duration: 600, eventsPerSecond: 40, settleTime: 0))
        try await Task.sleep(nanoseconds: 40_000_000)
        window.set(.inactive)
        let lost = await eventually { await engine.currentSnapshot.isTestWindowFocused == false }
        #expect(lost)
        try await Task.sleep(nanoseconds: 40_000_000)
        window.set(.ready(captureArea: CGRect(x: 100, y: 100, width: 400, height: 300)))
        let back = await eventually { await engine.currentSnapshot.isTestWindowFocused }
        #expect(back)
        await engine.stop()
        await engine.waitUntilIdle()

        let events = try repository.sessionEvents(sessionID: id)
        #expect(events.map(\.kind) == [.focusLost, .focusRegained])
        let report = try #require(try repository.report(sessionID: id))
        #expect(report.focusChanges == 2)
        #expect((report.reasons[.windowInactive] ?? 0) > 0)
        #expect(try repository.session(id: id)?.outcome == .stopped)
        #expect(await engine.currentSnapshot.focusChanges == 2)
    }

    @Test func permissionLostMidSessionEndsIt() async throws {
        let engine = makeEngine()
        let id = try await engine.start(plan: DiagnosticPlan(duration: 600, eventsPerSecond: 40, settleTime: 0))
        try await Task.sleep(nanoseconds: 40_000_000)
        let postedBefore = sink.requests.count
        window.setPermission(false)
        await engine.waitUntilIdle()
        #expect(sink.requests.count <= postedBefore + 1, "nothing is posted once permission is gone")

        let session = try #require(try repository.session(id: id))
        #expect(session.outcome == .permissionDenied)
        let last = try #require(try repository.generated(sessionID: id).last)
        #expect(last.status == .rejected && last.reason == .permissionDenied)
        let report = try #require(try repository.report(sessionID: id))
        #expect(report.permissionFailures == 1)
        #expect(report.sessionEvents.map(\.kind) == [.permissionLost])
        #expect(await engine.currentSnapshot.permissionFailures == 1)
    }

    @Test func closedWindowIsRecordedAsASessionEvent() async throws {
        let engine = makeEngine()
        let id = try await engine.start(plan: DiagnosticPlan(duration: 600, eventsPerSecond: 40, settleTime: 0))
        try await Task.sleep(nanoseconds: 30_000_000)
        window.set(.closed)
        await engine.waitUntilIdle()
        #expect(try repository.sessionEvents(sessionID: id).map(\.kind) == [.windowClosed])
        #expect(try repository.generated(sessionID: id).last?.reason == .windowClosed)
    }

    @Test func emergencyStopStillWorks() async throws {
        let engine = makeEngine()
        let id = try await engine.start(plan: DiagnosticPlan(duration: 600, eventsPerSecond: 60, settleTime: 5))
        try await Task.sleep(nanoseconds: 30_000_000)
        engine.emergencyStop()
        let atStop = sink.requests.count
        await engine.waitUntilIdle()
        #expect(sink.requests.count <= atStop + 1)
        #expect(try repository.session(id: id)?.outcome == .emergencyStop)
    }
}

// MARK: - View model

@MainActor
@Suite("Diagnostics model analytics", .serialized)
struct DiagnosticsModelAnalyticsTests {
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
        model.acceptUsagePolicy()
        let diagnostics = model.diagnostics
        sink.onCapture = { event in Task { @MainActor in diagnostics.receive(event) } }
        return model
    }

    private func runSession(_ model: DiagnosticsModel, _ plan: DiagnosticPlan) async throws -> UUID {
        model.plan = plan
        let before = model.sessions.count
        await model.start()
        #expect(model.errorMessage == nil)
        await model.engine.waitUntilIdle()
        let done = await eventually { await MainActor.run { !model.isActive && model.sessions.count == before + 1 } }
        #expect(done)
        return try #require(model.sessions.first?.id)
    }

    @Test func liveFeedAndRates() async throws {
        let app = makeAppModel()
        let model = app.diagnostics
        _ = try await runSession(model, DiagnosticPlan(duration: 5, eventsPerSecond: 20,
                                                       kinds: [.mouseClick, .keyboard], settleTime: 0.5))
        #expect(!model.liveFeed.isEmpty)
        #expect(model.liveFeed.count <= DiagnosticsModel.recentLimit)
        #expect(model.liveFeed.contains { $0.direction == .generated })
        #expect(model.liveFeed.contains { $0.direction == .received && $0.status == "tagged" })
        #expect(Set(model.liveFeed.map(\.kind)).isSubset(of: [.mouseClick, .keyboard]))
        #expect(Set(model.liveFeed.map(\.id)).count == model.liveFeed.count, "no entry is fed twice")
        #expect(model.receivedCounts[.mouseMove] == nil && model.receivedCounts[.scroll] == nil)

        model.resetCounters()
        #expect(model.liveFeed.isEmpty)
    }

    @Test func sampledRatesFollowTheCounters() async throws {
        final class Uptime: @unchecked Sendable { var value: TimeInterval = 0 }
        let uptime = Uptime()
        let model = DiagnosticsModel(database: database, probe: window, sink: sink, clock: FastClock(factor: 20),
                                     uptime: { uptime.value })
        model.sampleRates()
        for index in 0..<10 {
            model.receive(CapturedEvent(kind: .scroll, timestamp: DiagnosticTime.now(), tag: 0, detail: "\(index)"))
        }
        uptime.value = 2
        model.sampleRates()
        #expect(abs(model.liveRates.received - 5) < 1e-9)
        #expect(abs((model.liveRates.receivedByKind[.scroll] ?? 0) - 5) < 1e-9)
        #expect(model.liveRates.receivedByKind[.keyboard] == 0)
    }

    @Test func comparingHistoricalSessions() async throws {
        let app = makeAppModel()
        let model = app.diagnostics
        let first = try await runSession(model, DiagnosticPlan(duration: 5, eventsPerSecond: 10, kinds: [.keyboard],
                                                               settleTime: 0.5))
        sink.dropEvery = 4
        let second = try await runSession(model, DiagnosticPlan(duration: 5, eventsPerSecond: 10, kinds: [.keyboard],
                                                                settleTime: 0.5))
        #expect(model.historySelection == [second], "a finished session becomes the selection")
        #expect(model.comparison.isEmpty, "one session is not a comparison")

        model.historySelection = [first, second]
        #expect(model.comparison.map(\.id) == [first, second], "oldest first")
        let a = model.comparison[0], b = model.comparison[1]
        #expect(a.deliveryRate == 1)
        #expect(a.dropped == 0)
        #expect(b.missing == b.dispatched / 4)
        #expect(b.dropped == b.missing)
        #expect(b.deliveryRate ?? 1 < 1)
        #expect(a.meanLatencyMs != nil && a.p95LatencyMs != nil)

        // Matches the repository directly.
        let direct = try model.repository.comparison(sessionIDs: [second, first, first])
        #expect(direct == model.comparison)

        model.deleteSession(id: first)
        #expect(model.historySelection == [second])
        #expect(model.comparison.isEmpty)
        #expect(model.selectedSessionID == second)

        model.clearHistory()
        #expect(model.historySelection.isEmpty)
        #expect(model.comparison.isEmpty)
    }

    @Test func singleSelectionDrivesTheDetailReport() async throws {
        let app = makeAppModel()
        let model = app.diagnostics
        let first = try await runSession(model, DiagnosticPlan(duration: 5, eventsPerSecond: 10, kinds: [.scroll],
                                                               settleTime: 0))
        let second = try await runSession(model, DiagnosticPlan(duration: 5, eventsPerSecond: 10, kinds: [.scroll],
                                                                settleTime: 0))
        model.historySelection = [first]
        #expect(model.selectedSessionID == first)
        model.selectedSessionID = second
        #expect(model.historySelection == [second])
        #expect(model.selectedReport != nil)
    }

    @Test func existingProfilesAndHistorySurviveDiagnostics() async throws {
        let app = makeAppModel()
        let profiles = try ProfileRepository(database: database).all().count
        _ = try await runSession(app.diagnostics, DiagnosticPlan(duration: 5, eventsPerSecond: 10, settleTime: 0))
        #expect(try ProfileRepository(database: database).all().count == profiles)
    }
}
