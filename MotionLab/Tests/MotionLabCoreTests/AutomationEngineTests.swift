import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Testing
@testable import MotionLabCore

/// End-to-end engine tests. Each test gets a fresh fake environment, recording sink and
/// in-memory database. Serialized because they measure real (accelerated) time.
@Suite("Automation engine", .serialized)
struct AutomationEngineTests {
    let environment: FakeEnvironment
    let sink: RecordingSink
    let history: HistoryRepository

    init() throws {
        environment = FakeEnvironment()
        sink = RecordingSink(environment: environment)
        history = HistoryRepository(database: try DatabaseLocation.openInMemory())
    }

    private func makeEngine(factor: Double = 20, environment: FakeEnvironment? = nil,
                            sink: RecordingSink? = nil) -> AutomationEngine {
        AutomationEngine(environment: environment ?? self.environment, sink: sink ?? self.sink,
                         clock: FastClock(factor: factor), recorder: history,
                         tick: 1.0 / 60.0, checkpointInterval: 1, seed: 7)
    }

    private func finishedSessions() throws -> [SessionRecord] {
        try history.sessions().filter(\.isFinished)
    }

    private func expectStartThrows(_ engine: AutomationEngine, profile: AutomationProfile,
                                   _ matches: (AutomationError) -> Bool,
                                   sourceLocation: SourceLocation = #_sourceLocation) async {
        do {
            try await engine.start(profile: profile, target: testTarget, policy: SafetyPolicy())
            Issue.record("expected start to throw", sourceLocation: sourceLocation)
        } catch let error as AutomationError {
            #expect(matches(error), "unexpected error \(error)", sourceLocation: sourceLocation)
        } catch {
            Issue.record("unexpected error \(error)", sourceLocation: sourceLocation)
        }
    }

    // MARK: - Basic run

    @Test func completesSessionAndKeepsPointerInsideWindow() async throws {
        let engine = makeEngine()
        try await engine.start(profile: makeProfile(duration: 5), target: testTarget, policy: SafetyPolicy())
        await engine.waitUntilIdle()

        let snapshot = await engine.currentSnapshot
        #expect(snapshot.phase == .idle)
        #expect(snapshot.lastEndReason == .completed)
        #expect(sink.moves.count > 20)
        #expect(snapshot.counters.mouseEvents == sink.moves.count)

        let allowed = MotionPathGenerator.movementBounds(window: environment.window, inset: 20)
            .insetBy(dx: -0.01, dy: -0.01)
        for point in sink.moves {
            #expect(allowed.contains(point), "pointer left the target window: \(point)")
        }

        let sessions = try finishedSessions()
        #expect(sessions.count == 1)
        let session = try #require(sessions.first)
        #expect(session.endReason == .completed)
        #expect(session.counters.mouseEvents == sink.moves.count)
        #expect(abs(session.duration - 5) < 0.01)
        #expect(session.targetBundleIdentifier == "com.example.TestApp")
    }

    @Test func cannotStartOverlappingRuns() async throws {
        let engine = makeEngine(factor: 1)
        try await engine.start(profile: makeProfile(duration: 60), target: testTarget, policy: SafetyPolicy())
        await expectStartThrows(engine, profile: makeProfile(duration: 60)) { $0 == .alreadyRunning }
        await engine.stop()
        await engine.waitUntilIdle()
        #expect(try finishedSessions().count == 1)
    }

    @Test func startPreconditions() async throws {
        let engine = makeEngine()
        var invalid = makeProfile()
        invalid.mouse.isEnabled = false
        await expectStartThrows(engine, profile: invalid) {
            if case .invalidProfile = $0 { return true }
            return false
        }

        environment.setPermission(false)
        await expectStartThrows(engine, profile: makeProfile()) { $0 == .permissionDenied }

        environment.setPermission(true)
        environment.setStatus(.terminated)
        await expectStartThrows(engine, profile: makeProfile()) { $0 == .targetNotRunning("TestApp") }
        #expect(try history.sessions().isEmpty, "no session is recorded when start is refused")
    }

    // MARK: - Pause, stop, emergency stop

    @Test func pauseSuspendsEventsAndResumeContinues() async throws {
        let engine = makeEngine(factor: 1)
        try await engine.start(profile: makeProfile(duration: 60, mouseInterval: 0.2),
                               target: testTarget, policy: SafetyPolicy())
        let sink = self.sink
        #expect(await eventually { sink.moves.count > 5 })

        await engine.pause()
        try await Task.sleep(nanoseconds: 100_000_000)
        let pausedCount = sink.moves.count
        #expect(await engine.currentSnapshot.phase == .paused(.user))
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(sink.moves.count == pausedCount, "no events while paused")

        // Losing focus while paused by the user must not end the session.
        environment.setStatus(.inactive)
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(await engine.isRunning)

        await engine.resume()
        #expect(await eventually { sink.moves.count > pausedCount }, "events continue after resume")
        #expect(environment.activationCount > 0, "resume re-activates the target")
        #expect(await engine.currentSnapshot.phase == .running)

        await engine.stop()
        await engine.waitUntilIdle()
        #expect(try finishedSessions().first?.endReason == .userStopped)
    }

    @Test func emergencyStopHaltsEventsImmediately() async throws {
        let engine = makeEngine(factor: 1)
        try await engine.start(profile: makeProfile(duration: 60, keyboard: true, movementDuration: 2, mouseInterval: 0.2),
                               target: testTarget, policy: SafetyPolicy())
        let sink = self.sink
        #expect(await eventually { sink.moves.count > 3 })

        engine.emergencyStop() // nonisolated and synchronous
        let countAtStop = sink.total
        #expect(engine.killSwitch.isTripped)

        try await Task.sleep(nanoseconds: 200_000_000)
        #expect(sink.total <= countAtStop + 1, "at most an event already in flight")

        await engine.waitUntilIdle()
        let snapshot = await engine.currentSnapshot
        #expect(snapshot.phase == .idle)
        #expect(snapshot.lastEndReason == .emergencyStop)
        #expect(try finishedSessions().first?.endReason == .emergencyStop)
    }

    @Test func guardedSinkRefusesAfterKillSwitch() throws {
        let killSwitch = KillSwitch()
        let guarded = GuardedEventSink(base: sink, killSwitch: killSwitch)
        try guarded.moveMouse(to: .zero)
        killSwitch.trip()
        #expect(throws: CancellationError.self) { try guarded.moveMouse(to: .zero) }
        #expect(throws: CancellationError.self) { try guarded.type(.text("a"), targetPID: 1) }
        #expect(sink.total == 1)
    }

    // MARK: - Target safety

    @Test func targetTerminationStopsImmediately() async throws {
        let engine = makeEngine(factor: 1)
        try await engine.start(profile: makeProfile(duration: 60), target: testTarget, policy: SafetyPolicy())
        let sink = self.sink
        _ = await eventually { sink.moves.count > 2 }
        environment.setStatus(.terminated)
        await engine.waitUntilIdle()
        #expect(try finishedSessions().first?.endReason == .targetTerminated)
    }

    @Test func focusLossSuspendsEventsThenEndsAfterGrace() async throws {
        let engine = makeEngine(factor: 1)
        try await engine.start(profile: makeProfile(duration: 60), target: testTarget,
                               policy: SafetyPolicy(focusLossGracePeriod: 0.4))
        let sink = self.sink
        _ = await eventually { sink.moves.count > 2 }

        environment.setActivateMakesFrontmost(false)
        environment.setStatus(.inactive)
        try await Task.sleep(nanoseconds: 50_000_000)
        let countAfterLoss = sink.moves.count
        #expect(await engine.currentSnapshot.phase == .paused(.targetInactive))

        await engine.waitUntilIdle()
        #expect(sink.moves.count == countAfterLoss, "no events while the target is not frontmost")
        let session = try #require(try finishedSessions().first)
        #expect(session.endReason == .targetLost)
        let log = try history.logEntries(sessionID: session.id)
        #expect(log.contains { $0.level == .warning && $0.message.contains("no longer the active application") })
    }

    @Test func strictModeEndsSessionOnFirstFocusLoss() async throws {
        let engine = makeEngine(factor: 1)
        try await engine.start(profile: makeProfile(duration: 60), target: testTarget,
                               policy: SafetyPolicy(focusLossGracePeriod: 0))
        let sink = self.sink
        _ = await eventually { sink.moves.count > 1 }
        environment.setStatus(.inactive)
        await engine.waitUntilIdle()
        #expect(try finishedSessions().first?.endReason == .targetLost)
    }

    @Test func focusReturningWithinGraceContinuesSession() async throws {
        let engine = makeEngine(factor: 10)
        try await engine.start(profile: makeProfile(duration: 5), target: testTarget,
                               policy: SafetyPolicy(focusLossGracePeriod: 30))
        let sink = self.sink
        _ = await eventually { sink.moves.count > 2 }
        environment.setStatus(.inactive)
        try await Task.sleep(nanoseconds: 50_000_000)
        environment.setFrontmost()
        await engine.waitUntilIdle()
        #expect(try finishedSessions().first?.endReason == .completed)
    }

    @Test func targetThatNeverActivatesIsRejected() async throws {
        environment.setStatus(.inactive)
        environment.setActivateMakesFrontmost(false)
        let engine = makeEngine()
        try await engine.start(profile: makeProfile(), target: testTarget,
                               policy: SafetyPolicy(activationTimeout: 0.5))
        await engine.waitUntilIdle()
        #expect(sink.total == 0)
        let session = try #require(try finishedSessions().first)
        #expect(session.endReason == .targetLost)
        #expect(session.errorMessage != nil)
    }

    @Test func startActivatesBackgroundTarget() async throws {
        environment.setStatus(.inactive)
        let engine = makeEngine()
        try await engine.start(profile: makeProfile(duration: 5), target: testTarget, policy: SafetyPolicy())
        await engine.waitUntilIdle()
        #expect(environment.activationCount == 1)
        #expect(try finishedSessions().first?.endReason == .completed)
    }

    @Test func noWindowMeansNoPointerEvents() async throws {
        environment.setStatus(.frontmost(window: nil))
        let engine = makeEngine()
        try await engine.start(profile: makeProfile(duration: 5), target: testTarget, policy: SafetyPolicy())
        await engine.waitUntilIdle()
        #expect(sink.moves.isEmpty)
        #expect(try finishedSessions().first?.endReason == .completed)
    }

    @Test func permissionRevokedMidSessionStops() async throws {
        let engine = makeEngine(factor: 1)
        try await engine.start(profile: makeProfile(duration: 60), target: testTarget, policy: SafetyPolicy())
        let sink = self.sink
        _ = await eventually { sink.moves.count > 1 }
        environment.setPermission(false)
        await engine.waitUntilIdle()
        #expect(try finishedSessions().first?.endReason == .permissionDenied)
    }

    // MARK: - Keyboard safety

    @Test func keystrokesGoToTargetProcessOnly() async throws {
        let engine = makeEngine()
        try await engine.start(profile: makeProfile(duration: 5, mouse: false, keyboard: true, keyInterval: 0.1, text: "ab"),
                               target: testTarget, policy: SafetyPolicy())
        await engine.waitUntilIdle()
        #expect(sink.keystrokes.count > 10)
        #expect(Set(sink.keystrokePIDs) == [testTarget.processIdentifier])
        #expect(Array(sink.keystrokes.prefix(3)) == [.text("a"), .text("b"), .text("a")])
        #expect(try finishedSessions().first?.counters.keyboardEvents == sink.keystrokes.count)
    }

    @Test func passwordFieldNeverReceivesKeystrokes() async throws {
        environment.setFocus(.secureField)
        let engine = makeEngine()
        try await engine.start(profile: makeProfile(duration: 5, mouse: false, keyboard: true, keyInterval: 0.1),
                               target: testTarget, policy: SafetyPolicy())
        await engine.waitUntilIdle()
        #expect(sink.keystrokes.isEmpty)
        let session = try #require(try finishedSessions().first)
        #expect(session.counters.blockedKeystrokes > 10)
        #expect(session.counters.keyboardEvents == 0)
        let warnings = try history.logEntries(sessionID: session.id).filter { $0.message.contains("password field") }
        #expect(warnings.count == 1, "the warning is logged once per change, not per keystroke")
    }

    @Test(arguments: [FocusAssessment.secureInputActive, .otherApplication, .noFocusedElement,
                      .nonTextElement(role: "AXButton")])
    func secureInputAndForeignFocusAreWithheld(focus: FocusAssessment) async throws {
        environment.setFocus(focus)
        let engine = makeEngine(factor: 40)
        try await engine.start(profile: makeProfile(duration: 5, mouse: false, keyboard: true, keyInterval: 0.2),
                               target: testTarget, policy: SafetyPolicy())
        await engine.waitUntilIdle()
        #expect(sink.keystrokes.isEmpty, "\(focus) must not receive keystrokes")
    }

    // MARK: - Scheduling

    @Test func runsConfiguredNumberOfSessionsWithPauses() async throws {
        let engine = makeEngine(factor: 40)
        try await engine.start(profile: makeProfile(duration: 5, sessions: 3, pause: 2), target: testTarget,
                               policy: SafetyPolicy())
        await engine.waitUntilIdle()
        let sessions = try finishedSessions()
        #expect(sessions.count == 3)
        #expect(sessions.allSatisfy { $0.endReason == .completed })
        let snapshot = await engine.currentSnapshot
        #expect(snapshot.runCounters.mouseEvents == sessions.map(\.counters.mouseEvents).reduce(0, +))
        // Sessions never overlap: each starts after the previous one ended.
        let ordered = sessions.sorted { $0.startedAt < $1.startedAt }
        for (previous, next) in zip(ordered, ordered.dropFirst()) {
            let previousEnd = try #require(previous.endedAt)
            #expect(previousEnd <= next.startedAt)
        }
    }

    @Test func stopDuringPauseBetweenSessions() async throws {
        let engine = makeEngine(factor: 20)
        try await engine.start(profile: makeProfile(duration: 5, sessions: 3, pause: 600), target: testTarget,
                               policy: SafetyPolicy())
        #expect(await eventually { await engine.currentSnapshot.phase == .betweenSessions })
        await engine.stop()
        await engine.waitUntilIdle()
        #expect(try finishedSessions().count == 1)
        #expect(await engine.currentSnapshot.lastEndReason == .userStopped)
    }

    @Test func engineCanRestartAfterStop() async throws {
        let engine = makeEngine(factor: 40)
        try await engine.start(profile: makeProfile(duration: 5), target: testTarget, policy: SafetyPolicy())
        engine.emergencyStop()
        await engine.waitUntilIdle()
        try await engine.start(profile: makeProfile(duration: 5), target: testTarget, policy: SafetyPolicy())
        await engine.waitUntilIdle()
        let reasons = try finishedSessions().compactMap(\.endReason)
        #expect(Set(reasons) == [.emergencyStop, .completed])
    }

    @Test func snapshotsArePublished() async throws {
        let engine = makeEngine(factor: 40)
        let updates = engine.updates
        let collector = Task { () -> [EnginePhase] in
            var phases: [EnginePhase] = []
            for await snapshot in updates {
                if phases.last != snapshot.phase { phases.append(snapshot.phase) }
                if snapshot.phase == .idle, snapshot.lastEndReason != nil { break }
            }
            return phases
        }
        try await engine.start(profile: makeProfile(duration: 5), target: testTarget, policy: SafetyPolicy())
        await engine.waitUntilIdle()
        let phases = await collector.value
        #expect(phases.first == .starting)
        #expect(phases.contains(.running))
        #expect(phases.last == .idle)
    }
}

@Suite("Kill switch")
struct KillSwitchTests {
    @Test func generationAdvancesOnReset() {
        let killSwitch = KillSwitch()
        let first = killSwitch.generation
        killSwitch.trip()
        #expect(killSwitch.isTripped)
        killSwitch.reset()
        #expect(!killSwitch.isTripped)
        #expect(killSwitch.generation == first + 1)
    }
}

@Suite("Target safety list")
struct TargetSafetyListTests {
    @Test func sensitiveAppsAreRefused() async throws {
        let keychain = TargetApplication(processIdentifier: 7, bundleIdentifier: "com.apple.keychainaccess",
                                         name: "Keychain Access")
        #expect(TargetSafetyList.isBlocked(keychain))
        #expect(!TargetSafetyList.isBlocked(testTarget))

        let engine = AutomationEngine(environment: FakeEnvironment(), sink: RecordingSink(), recorder: nil)
        await #expect(throws: AutomationError.targetNotAllowed("Keychain Access")) {
            try await engine.start(profile: makeProfile(), target: keychain, policy: SafetyPolicy())
        }
    }
}
