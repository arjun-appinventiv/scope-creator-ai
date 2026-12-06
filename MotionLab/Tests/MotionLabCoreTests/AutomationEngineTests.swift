import XCTest
@testable import MotionLabCore

final class AutomationEngineTests: XCTestCase {
    private var environment: FakeEnvironment!
    private var sink: RecordingSink!
    private var history: HistoryRepository!

    override func setUpWithError() throws {
        environment = FakeEnvironment()
        sink = RecordingSink(environment: environment)
        history = HistoryRepository(database: try DatabaseLocation.openInMemory())
    }

    private func makeEngine(factor: Double = 20) -> AutomationEngine {
        AutomationEngine(environment: environment, sink: sink, clock: FastClock(factor: factor),
                         recorder: history, tick: 1.0 / 60.0, checkpointInterval: 1, seed: 7)
    }

    private func finishedSessions() throws -> [SessionRecord] {
        try history.sessions().filter(\.isFinished)
    }

    // MARK: - Basic run

    func testCompletesSessionAndKeepsPointerInsideWindow() async throws {
        let engine = makeEngine()
        try await engine.start(profile: makeProfile(duration: 5), target: testTarget, policy: SafetyPolicy())
        await engine.waitUntilIdle()

        let snapshot = await engine.currentSnapshot
        XCTAssertEqual(snapshot.phase, .idle)
        XCTAssertEqual(snapshot.lastEndReason, .completed)
        XCTAssertGreaterThan(sink.moves.count, 20)
        XCTAssertEqual(snapshot.counters.mouseEvents, sink.moves.count)

        let allowed = MotionPathGenerator.movementBounds(window: environment.window, inset: 20).insetBy(dx: -0.01, dy: -0.01)
        for point in sink.moves {
            XCTAssertTrue(allowed.contains(point), "pointer left the target window: \(point)")
        }

        let sessions = try finishedSessions()
        XCTAssertEqual(sessions.count, 1)
        XCTAssertEqual(sessions[0].endReason, .completed)
        XCTAssertEqual(sessions[0].counters.mouseEvents, sink.moves.count)
        XCTAssertEqual(sessions[0].duration, 5, accuracy: 0.01)
        XCTAssertEqual(sessions[0].targetBundleIdentifier, "com.example.TestApp")
    }

    func testCannotStartOverlappingRuns() async throws {
        let engine = makeEngine(factor: 1)
        try await engine.start(profile: makeProfile(duration: 60), target: testTarget, policy: SafetyPolicy())
        do {
            try await engine.start(profile: makeProfile(duration: 60), target: testTarget, policy: SafetyPolicy())
            XCTFail("second start should throw")
        } catch let error as AutomationError {
            XCTAssertEqual(error, .alreadyRunning)
        }
        await engine.stop()
        await engine.waitUntilIdle()
        XCTAssertEqual(try finishedSessions().count, 1)
    }

    func testStartPreconditions() async throws {
        let engine = makeEngine()
        var invalid = makeProfile()
        invalid.mouse.isEnabled = false
        await assertStartThrows(engine, profile: invalid) {
            if case .invalidProfile = $0 { return true }
            return false
        }

        environment.setPermission(false)
        await assertStartThrows(engine, profile: makeProfile()) { $0 == .permissionDenied }

        environment.setPermission(true)
        environment.setStatus(.terminated)
        await assertStartThrows(engine, profile: makeProfile()) { $0 == .targetNotRunning("TestApp") }
        XCTAssertTrue(try history.sessions().isEmpty, "no session is recorded when start is refused")
    }

    private func assertStartThrows(_ engine: AutomationEngine, profile: AutomationProfile,
                                   file: StaticString = #filePath, line: UInt = #line,
                                   _ matches: (AutomationError) -> Bool) async {
        do {
            try await engine.start(profile: profile, target: testTarget, policy: SafetyPolicy())
            XCTFail("expected start to throw", file: file, line: line)
        } catch let error as AutomationError {
            XCTAssertTrue(matches(error), "unexpected error \(error)", file: file, line: line)
        } catch {
            XCTFail("unexpected error \(error)", file: file, line: line)
        }
    }

    // MARK: - Pause, stop, emergency stop

    func testPauseSuspendsEventsAndResumeContinues() async throws {
        let engine = makeEngine(factor: 1)
        try await engine.start(profile: makeProfile(duration: 60, mouseInterval: 0.2),
                               target: testTarget, policy: SafetyPolicy())
        let sink = self.sink!
        let gotEvents = await eventually { sink.moves.count > 5 }
        XCTAssertTrue(gotEvents)

        await engine.pause()
        try await Task.sleep(nanoseconds: 100_000_000)
        let pausedCount = sink.moves.count
        let pausedPhase = await engine.currentSnapshot.phase
        XCTAssertEqual(pausedPhase, .paused(.user))
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(sink.moves.count, pausedCount, "no events while paused")

        // Losing focus while paused by the user must not end the session.
        environment.setStatus(.inactive)
        try await Task.sleep(nanoseconds: 100_000_000)
        let stillRunning = await engine.isRunning
        XCTAssertTrue(stillRunning)

        await engine.resume()
        let resumed = await eventually { sink.moves.count > pausedCount }
        XCTAssertTrue(resumed, "events continue after resume")
        XCTAssertGreaterThan(environment.activationCount, 0, "resume re-activates the target")
        let phase = await engine.currentSnapshot.phase
        XCTAssertEqual(phase, .running)

        await engine.stop()
        await engine.waitUntilIdle()
        XCTAssertEqual(try finishedSessions().first?.endReason, .userStopped)
    }

    func testEmergencyStopHaltsEventsImmediately() async throws {
        let engine = makeEngine(factor: 1)
        try await engine.start(profile: makeProfile(duration: 60, keyboard: true, movementDuration: 2, mouseInterval: 0.2),
                               target: testTarget, policy: SafetyPolicy())
        let sink = self.sink!
        let started = await eventually { sink.moves.count > 3 }
        XCTAssertTrue(started)

        engine.emergencyStop() // nonisolated and synchronous
        let countAtStop = sink.total
        XCTAssertTrue(engine.killSwitch.isTripped)

        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertLessThanOrEqual(sink.total, countAtStop + 1, "at most an event already in flight")

        await engine.waitUntilIdle()
        let snapshot = await engine.currentSnapshot
        XCTAssertEqual(snapshot.phase, .idle)
        XCTAssertEqual(snapshot.lastEndReason, .emergencyStop)
        XCTAssertEqual(try finishedSessions().first?.endReason, .emergencyStop)
    }

    func testGuardedSinkRefusesAfterKillSwitch() {
        let killSwitch = KillSwitch()
        let guarded = GuardedEventSink(base: sink, killSwitch: killSwitch)
        XCTAssertNoThrow(try guarded.moveMouse(to: .zero))
        killSwitch.trip()
        XCTAssertThrowsError(try guarded.moveMouse(to: .zero))
        XCTAssertThrowsError(try guarded.type(.text("a"), targetPID: 1))
        XCTAssertEqual(sink.total, 1)
    }

    // MARK: - Target safety

    func testTargetTerminationStopsImmediately() async throws {
        let engine = makeEngine(factor: 1)
        try await engine.start(profile: makeProfile(duration: 60), target: testTarget, policy: SafetyPolicy())
        let sink = self.sink!
        _ = await eventually { sink.moves.count > 2 }
        environment.setStatus(.terminated)
        await engine.waitUntilIdle()
        XCTAssertEqual(try finishedSessions().first?.endReason, .targetTerminated)
    }

    func testFocusLossSuspendsEventsThenEndsAfterGrace() async throws {
        let engine = makeEngine(factor: 1)
        try await engine.start(profile: makeProfile(duration: 60), target: testTarget,
                               policy: SafetyPolicy(focusLossGracePeriod: 0.4))
        let sink = self.sink!
        _ = await eventually { sink.moves.count > 2 }

        environment.setActivateMakesFrontmost(false)
        environment.setStatus(.inactive)
        try await Task.sleep(nanoseconds: 50_000_000)
        let countAfterLoss = sink.moves.count
        let phase = await engine.currentSnapshot.phase
        XCTAssertEqual(phase, .paused(.targetInactive))

        await engine.waitUntilIdle()
        XCTAssertEqual(sink.moves.count, countAfterLoss, "no events while the target is not frontmost")
        XCTAssertEqual(try finishedSessions().first?.endReason, .targetLost)
        let log = try history.logEntries(sessionID: try XCTUnwrap(finishedSessions().first?.id))
        XCTAssertTrue(log.contains { $0.level == .warning && $0.message.contains("no longer the active application") })
    }

    func testStrictModeEndsSessionOnFirstFocusLoss() async throws {
        let engine = makeEngine(factor: 1)
        try await engine.start(profile: makeProfile(duration: 60), target: testTarget,
                               policy: SafetyPolicy(focusLossGracePeriod: 0))
        let sink = self.sink!
        _ = await eventually { sink.moves.count > 1 }
        environment.setStatus(.inactive)
        await engine.waitUntilIdle()
        XCTAssertEqual(try finishedSessions().first?.endReason, .targetLost)
    }

    func testFocusReturningWithinGraceContinuesSession() async throws {
        let engine = makeEngine(factor: 10)
        try await engine.start(profile: makeProfile(duration: 5), target: testTarget,
                               policy: SafetyPolicy(focusLossGracePeriod: 30))
        let sink = self.sink!
        _ = await eventually { sink.moves.count > 2 }
        environment.setStatus(.inactive)
        try await Task.sleep(nanoseconds: 50_000_000)
        environment.setFrontmost()
        await engine.waitUntilIdle()
        XCTAssertEqual(try finishedSessions().first?.endReason, .completed)
    }

    func testTargetThatNeverActivatesIsRejected() async throws {
        environment.setStatus(.inactive)
        environment.setActivateMakesFrontmost(false)
        let engine = makeEngine()
        try await engine.start(profile: makeProfile(), target: testTarget,
                               policy: SafetyPolicy(activationTimeout: 0.5))
        await engine.waitUntilIdle()
        XCTAssertEqual(sink.total, 0)
        let session = try XCTUnwrap(finishedSessions().first)
        XCTAssertEqual(session.endReason, .targetLost)
        XCTAssertNotNil(session.errorMessage)
    }

    func testStartActivatesBackgroundTarget() async throws {
        environment.setStatus(.inactive)
        let engine = makeEngine()
        try await engine.start(profile: makeProfile(duration: 5), target: testTarget, policy: SafetyPolicy())
        await engine.waitUntilIdle()
        XCTAssertEqual(environment.activationCount, 1)
        XCTAssertEqual(try finishedSessions().first?.endReason, .completed)
    }

    func testNoWindowMeansNoPointerEvents() async throws {
        environment.setStatus(.frontmost(window: nil))
        let engine = makeEngine()
        try await engine.start(profile: makeProfile(duration: 5), target: testTarget, policy: SafetyPolicy())
        await engine.waitUntilIdle()
        XCTAssertTrue(sink.moves.isEmpty)
        XCTAssertEqual(try finishedSessions().first?.endReason, .completed)
    }

    func testPermissionRevokedMidSessionStops() async throws {
        let engine = makeEngine(factor: 1)
        try await engine.start(profile: makeProfile(duration: 60), target: testTarget, policy: SafetyPolicy())
        let sink = self.sink!
        _ = await eventually { sink.moves.count > 1 }
        environment.setPermission(false)
        await engine.waitUntilIdle()
        XCTAssertEqual(try finishedSessions().first?.endReason, .permissionDenied)
    }

    // MARK: - Keyboard safety

    func testKeystrokesGoToTargetProcessOnly() async throws {
        let engine = makeEngine()
        try await engine.start(profile: makeProfile(duration: 5, mouse: false, keyboard: true, keyInterval: 0.1, text: "ab"),
                               target: testTarget, policy: SafetyPolicy())
        await engine.waitUntilIdle()
        XCTAssertGreaterThan(sink.keystrokes.count, 10)
        XCTAssertEqual(Set(sink.keystrokePIDs), [testTarget.processIdentifier])
        XCTAssertEqual(Array(sink.keystrokes.prefix(3)), [.text("a"), .text("b"), .text("a")])
        XCTAssertEqual(try finishedSessions().first?.counters.keyboardEvents, sink.keystrokes.count)
    }

    func testPasswordFieldNeverReceivesKeystrokes() async throws {
        environment.setFocus(.secureField)
        let engine = makeEngine()
        try await engine.start(profile: makeProfile(duration: 5, mouse: false, keyboard: true, keyInterval: 0.1),
                               target: testTarget, policy: SafetyPolicy())
        await engine.waitUntilIdle()
        XCTAssertTrue(sink.keystrokes.isEmpty)
        let session = try XCTUnwrap(finishedSessions().first)
        XCTAssertGreaterThan(session.counters.blockedKeystrokes, 10)
        XCTAssertEqual(session.counters.keyboardEvents, 0)
        let warnings = try history.logEntries(sessionID: session.id).filter { $0.message.contains("password field") }
        XCTAssertEqual(warnings.count, 1, "the warning is logged once per change, not per keystroke")
    }

    func testSecureInputAndForeignFocusAreWithheld() async throws {
        for focus in [FocusAssessment.secureInputActive, .otherApplication, .noFocusedElement,
                      .nonTextElement(role: "AXButton")] {
            environment = FakeEnvironment()
            sink = RecordingSink(environment: environment)
            environment.setFocus(focus)
            let engine = makeEngine(factor: 40)
            try await engine.start(profile: makeProfile(duration: 5, mouse: false, keyboard: true, keyInterval: 0.2),
                                   target: testTarget, policy: SafetyPolicy())
            await engine.waitUntilIdle()
            XCTAssertTrue(sink.keystrokes.isEmpty, "\(focus) must not receive keystrokes")
        }
    }

    // MARK: - Scheduling

    func testRunsConfiguredNumberOfSessionsWithPauses() async throws {
        let engine = makeEngine(factor: 40)
        try await engine.start(profile: makeProfile(duration: 5, sessions: 3, pause: 2), target: testTarget,
                               policy: SafetyPolicy())
        await engine.waitUntilIdle()
        let sessions = try finishedSessions()
        XCTAssertEqual(sessions.count, 3)
        XCTAssertTrue(sessions.allSatisfy { $0.endReason == .completed })
        let snapshot = await engine.currentSnapshot
        XCTAssertEqual(snapshot.runCounters.mouseEvents, sessions.map(\.counters.mouseEvents).reduce(0, +))
        // Sessions never overlap: each starts after the previous one ended.
        let ordered = sessions.sorted { $0.startedAt < $1.startedAt }
        for (previous, next) in zip(ordered, ordered.dropFirst()) {
            XCTAssertLessThanOrEqual(try XCTUnwrap(previous.endedAt), next.startedAt)
        }
    }

    func testStopDuringPauseBetweenSessions() async throws {
        let engine = makeEngine(factor: 20)
        try await engine.start(profile: makeProfile(duration: 5, sessions: 3, pause: 600), target: testTarget,
                               policy: SafetyPolicy())
        let waiting = await eventually { await engine.currentSnapshot.phase == .betweenSessions }
        XCTAssertTrue(waiting)
        await engine.stop()
        await engine.waitUntilIdle()
        XCTAssertEqual(try finishedSessions().count, 1)
        let reason = await engine.currentSnapshot.lastEndReason
        XCTAssertEqual(reason, .userStopped)
    }

    func testEngineCanRestartAfterStop() async throws {
        let engine = makeEngine(factor: 40)
        try await engine.start(profile: makeProfile(duration: 5), target: testTarget, policy: SafetyPolicy())
        engine.emergencyStop()
        await engine.waitUntilIdle()
        try await engine.start(profile: makeProfile(duration: 5), target: testTarget, policy: SafetyPolicy())
        await engine.waitUntilIdle()
        let reasons = try finishedSessions().compactMap(\.endReason)
        XCTAssertEqual(Set(reasons), [.emergencyStop, .completed])
    }

    func testSnapshotsArePublished() async throws {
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
        XCTAssertEqual(phases.first, .starting)
        XCTAssertTrue(phases.contains(.running))
        XCTAssertEqual(phases.last, .idle)
    }
}

final class KillSwitchTests: XCTestCase {
    func testGenerationAdvancesOnReset() {
        let killSwitch = KillSwitch()
        let first = killSwitch.generation
        killSwitch.trip()
        XCTAssertTrue(killSwitch.isTripped)
        killSwitch.reset()
        XCTAssertFalse(killSwitch.isTripped)
        XCTAssertEqual(killSwitch.generation, first + 1)
    }
}

final class TargetSafetyListTests: XCTestCase {
    func testSensitiveAppsAreRefused() async throws {
        let keychain = TargetApplication(processIdentifier: 7, bundleIdentifier: "com.apple.keychainaccess", name: "Keychain Access")
        XCTAssertTrue(TargetSafetyList.isBlocked(keychain))
        XCTAssertFalse(TargetSafetyList.isBlocked(testTarget))

        let environment = FakeEnvironment()
        let engine = AutomationEngine(environment: environment, sink: RecordingSink(), recorder: nil)
        do {
            try await engine.start(profile: makeProfile(), target: keychain, policy: SafetyPolicy())
            XCTFail("blocked target must be refused")
        } catch let error as AutomationError {
            XCTAssertEqual(error, .targetNotAllowed("Keychain Access"))
        }
    }
}
