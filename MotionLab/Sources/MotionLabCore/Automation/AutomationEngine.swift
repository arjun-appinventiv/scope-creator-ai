import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

public enum AutomationError: Error, Equatable, LocalizedError {
    case alreadyRunning
    case invalidProfile([String])
    case permissionDenied
    case targetNotRunning(String)
    case targetDidNotActivate(String)
    case targetNotAllowed(String)

    public var errorDescription: String? {
        switch self {
        case .alreadyRunning:
            "Automation is already running. Stop it before starting another run."
        case .invalidProfile(let issues):
            "The profile is not valid: " + issues.joined(separator: " ")
        case .permissionDenied:
            "MotionLab needs Accessibility permission to send test events. Grant it in System Settings > Privacy & Security > Accessibility."
        case .targetNotRunning(let name):
            "\(name) is not running."
        case .targetDidNotActivate(let name):
            "\(name) did not become the active application."
        case .targetNotAllowed(let name):
            "\(name) handles passwords or system security settings, so MotionLab will not send events to it."
        }
    }

    var endReason: EndReason {
        switch self {
        case .alreadyRunning, .invalidProfile, .targetNotAllowed: .error
        case .permissionDenied: .permissionDenied
        case .targetNotRunning: .targetTerminated
        case .targetDidNotActivate: .targetLost
        }
    }
}

/// Decides whether a keystroke may be delivered given what holds keyboard focus.
public enum KeyboardFocusPolicy {
    public enum Decision: Equatable, Sendable {
        case deliver
        case withhold(String)
    }

    public static func decide(_ focus: FocusAssessment, requireTextInput: Bool) -> Decision {
        switch focus {
        case .textInput:
            return .deliver
        case .nonTextElement(let role):
            return requireTextInput
                ? .withhold("Keystrokes withheld: focused element (\(role)) is not a text input.")
                : .deliver
        case .secureField:
            return .withhold("Keystrokes withheld: a password field has focus.")
        case .secureInputActive:
            return .withhold("Keystrokes withheld: macOS Secure Event Input is active.")
        case .otherApplication:
            return .withhold("Keystrokes withheld: keyboard focus belongs to another application.")
        case .noFocusedElement:
            return .withhold("Keystrokes withheld: nothing in the target has keyboard focus.")
        case .unavailable(let reason):
            return .withhold("Keystrokes withheld: focus could not be verified (\(reason)).")
        }
    }
}

/// Runs automation sessions against one authorised target.
///
/// Guarantees
/// - Only one run at a time: `start` throws `alreadyRunning` while a run is active, and all
///   state lives in this actor, so sessions can never overlap.
/// - Every event is preceded by a synchronous kill-switch check and a target check: events are
///   only produced while the target is the frontmost application, pointer positions are confined
///   to the target's front window, and keystrokes go to the target process only, never to a
///   password field.
/// - The run is always finite (`sessionCount` sessions of `sessionDuration` seconds).
public actor AutomationEngine {
    public nonisolated let updates: AsyncStream<EngineSnapshot>
    public nonisolated let killSwitch: KillSwitch

    private let continuation: AsyncStream<EngineSnapshot>.Continuation
    private let environment: any TargetEnvironment
    private let sink: GuardedEventSink
    private let clock: any AutomationClock
    private let recorder: (any SessionRecorder)?
    private let tick: TimeInterval
    private let checkpointInterval: TimeInterval
    private var rng: SeededRandomGenerator

    private var snapshot = EngineSnapshot()
    private var runTask: Task<Void, Never>?
    private var userPaused = false
    private var resumeRequested = false
    private var requestedEnd: EndReason?

    public init(
        environment: any TargetEnvironment,
        sink: any EventSink,
        clock: any AutomationClock = SystemClock(),
        recorder: (any SessionRecorder)?,
        killSwitch: KillSwitch = KillSwitch(),
        tick: TimeInterval = 1.0 / 60.0,
        checkpointInterval: TimeInterval = 2,
        seed: UInt64 = UInt64.random(in: 1...UInt64.max)
    ) {
        let (stream, continuation) = AsyncStream.makeStream(of: EngineSnapshot.self,
                                                            bufferingPolicy: .bufferingNewest(64))
        self.updates = stream
        self.continuation = continuation
        self.environment = environment
        self.killSwitch = killSwitch
        self.sink = GuardedEventSink(base: sink, killSwitch: killSwitch)
        self.clock = clock
        self.recorder = recorder
        self.tick = tick
        self.checkpointInterval = checkpointInterval
        self.rng = SeededRandomGenerator(seed: seed)
    }

    deinit {
        continuation.finish()
    }

    // MARK: - Public control

    public var currentSnapshot: EngineSnapshot { snapshot }
    public var isRunning: Bool { runTask != nil }

    /// Starts a run. Throws if a run is already active or preconditions fail.
    public func start(profile: AutomationProfile, target: TargetApplication, policy: SafetyPolicy) throws {
        guard runTask == nil else { throw AutomationError.alreadyRunning }
        let profile = profile.clamped()
        let issues = profile.validationIssues
        guard issues.isEmpty else { throw AutomationError.invalidProfile(issues) }
        guard !TargetSafetyList.isBlocked(target) else { throw AutomationError.targetNotAllowed(target.name) }
        guard environment.isInputPermissionGranted() else { throw AutomationError.permissionDenied }
        guard environment.status(of: target) != .terminated else {
            throw AutomationError.targetNotRunning(target.name)
        }

        killSwitch.reset()
        userPaused = false
        resumeRequested = false
        requestedEnd = nil

        var fresh = EngineSnapshot()
        fresh.phase = .starting
        fresh.profileID = profile.id
        fresh.profileName = profile.name
        fresh.target = target
        fresh.sessionCount = profile.schedule.sessionCount
        fresh.sessionDuration = profile.schedule.sessionDuration
        fresh.messageSequence = snapshot.messageSequence
        snapshot = fresh
        publish(message: "Starting \"\(profile.name)\" on \(target.name).")

        runTask = Task {
            await self.run(profile: profile, target: target, policy: policy)
        }
    }

    public func pause() {
        guard runTask != nil, !userPaused else { return }
        userPaused = true
        resumeRequested = false
        snapshot.phase = .paused(.user)
        snapshot.focusGraceRemaining = nil
        publish(message: "Paused. No events are generated while paused.")
    }

    public func resume() {
        guard runTask != nil, userPaused else { return }
        userPaused = false
        resumeRequested = true
        publish(message: "Resuming: re-activating \(snapshot.target?.name ?? "target").")
    }

    /// Ends the run. The current session is recorded with `reason`.
    public func stop(reason: EndReason = .userStopped) {
        stop(reason: reason, generation: nil)
    }

    private func stop(reason: EndReason, generation: UInt64?) {
        guard runTask != nil else { return }
        // A delayed emergency stop must never end a run started after it was pressed.
        if let generation, generation != killSwitch.generation { return }
        if requestedEnd == nil { requestedEnd = reason }
        killSwitch.trip()
        runTask?.cancel()
    }

    /// Emergency stop. Callable from any thread: the kill switch trips synchronously, so no further
    /// event can be posted even before the actor processes the stop.
    public nonisolated func emergencyStop() {
        let generation = killSwitch.generation
        killSwitch.trip()
        Task { await self.stop(reason: .emergencyStop, generation: generation) }
    }

    /// Waits for the current run, if any, to finish recording.
    public func waitUntilIdle() async {
        await runTask?.value
    }

    // MARK: - Run loop

    private func run(profile: AutomationProfile, target: TargetApplication, policy: SafetyPolicy) async {
        var finalReason: EndReason = .completed
        var finalError: String?
        let count = profile.schedule.sessionCount

        for index in 1...count {
            if index > 1 {
                if let reason = await waitBetweenSessions(profile.schedule.pauseBetweenSessions, target: target) {
                    finalReason = reason
                    break
                }
            }
            let (reason, error) = await runSession(index: index, profile: profile, target: target, policy: policy)
            if reason != .completed {
                finalReason = reason
                finalError = error
                break
            }
        }

        runTask = nil
        userPaused = false
        resumeRequested = false
        snapshot.phase = .idle
        snapshot.focusGraceRemaining = nil
        snapshot.nextSessionAt = nil
        snapshot.sessionStartedAt = nil
        snapshot.lastEndReason = finalReason
        if finalReason == .completed {
            publish(message: "Run finished: \(count) session(s) completed.")
        } else {
            let suffix = finalError.map { " \($0)" } ?? ""
            publish(message: "Automation ended: \(finalReason.displayName).\(suffix)",
                    level: finalReason.isInterruption ? .warning : .info)
        }
    }

    /// Returns an end reason if the run must stop during the wait.
    private func waitBetweenSessions(_ seconds: TimeInterval, target: TargetApplication) async -> EndReason? {
        var remaining = seconds
        var last = clock.now()
        snapshot.phase = .betweenSessions
        snapshot.nextSessionAt = Date().addingTimeInterval(seconds)
        publish(message: "Next session starts in \(Int(seconds.rounded())) s.")
        do {
            while remaining > 0 {
                try checkStop()
                let now = clock.now()
                let dt = max(0, now - last)
                last = now
                if environment.status(of: target) == .terminated {
                    publish(message: "\(target.name) quit. Automation stopped.", level: .error)
                    return .targetTerminated
                }
                if userPaused {
                    if snapshot.phase != .paused(.user) { snapshot.phase = .paused(.user); publish() }
                } else {
                    if snapshot.phase != .betweenSessions {
                        snapshot.phase = .betweenSessions
                        resumeRequested = false
                    }
                    remaining -= dt
                    snapshot.nextSessionAt = Date().addingTimeInterval(max(0, remaining))
                }
                try await clock.sleep(seconds: min(0.1, max(remaining, 0.01)))
            }
        } catch {
            return resolvedStopReason()
        }
        snapshot.nextSessionAt = nil
        return nil
    }

    private func runSession(index: Int, profile: AutomationProfile, target: TargetApplication,
                            policy: SafetyPolicy) async -> (EndReason, String?) {
        let sessionID = UUID()
        let startedAt = Date()
        snapshot.sessionID = sessionID
        snapshot.sessionIndex = index
        snapshot.sessionStartedAt = startedAt
        snapshot.activeElapsed = 0
        snapshot.counters = SessionCounters()
        snapshot.phase = .starting

        let record = SessionRecord(id: sessionID, profileID: profile.id, profileName: profile.name,
                                   targetName: target.name, targetBundleIdentifier: target.bundleIdentifier,
                                   startedAt: startedAt)
        do {
            try recorder?.sessionStarted(record)
        } catch {
            publish(message: "Session history could not be written: \(error.localizedDescription)", level: .warning)
        }
        log(.info, "Session \(index) of \(profile.schedule.sessionCount) started.")

        var reason: EndReason
        var errorMessage: String?
        do {
            reason = try await sessionBody(profile: profile, target: target, policy: policy)
        } catch let error as AutomationError {
            reason = error.endReason
            errorMessage = error.localizedDescription
        } catch is CancellationError {
            reason = resolvedStopReason()
        } catch {
            if killSwitch.isTripped || Task.isCancelled {
                reason = resolvedStopReason()
            } else {
                reason = .error
                errorMessage = error.localizedDescription
            }
        }

        if let errorMessage {
            log(.error, errorMessage)
        } else if reason.isInterruption {
            log(.warning, "Session interrupted: \(reason.displayName).")
        } else {
            log(.info, "Session ended: \(reason.displayName).")
        }
        do {
            try recorder?.sessionFinished(id: sessionID, endedAt: Date(), duration: snapshot.activeElapsed,
                                          counters: snapshot.counters, reason: reason, errorMessage: errorMessage)
        } catch {
            publish(message: "Session history could not be written: \(error.localizedDescription)", level: .warning)
        }
        snapshot.focusGraceRemaining = nil
        snapshot.sessionStartedAt = nil
        publish()
        return (reason, errorMessage)
    }

    // swiftlint:disable:next function_body_length cyclomatic_complexity
    private func sessionBody(profile: AutomationProfile, target: TargetApplication,
                             policy: SafetyPolicy) async throws -> EndReason {
        guard environment.isInputPermissionGranted() else { throw AutomationError.permissionDenied }
        guard try await ensureFrontmost(target, timeout: policy.activationTimeout) else {
            if environment.status(of: target) == .terminated { throw AutomationError.targetNotRunning(target.name) }
            throw AutomationError.targetDidNotActivate(target.name)
        }

        var planner = KeystrokePlanner(text: profile.keyboard.testText,
                                       allowReturnAndTab: profile.keyboard.allowReturnAndTab)
        var last = clock.now()
        var nextMouseAt = last
        var nextKeyAt = last + min(0.5, profile.keyboard.interval)
        var stroke: [CGPoint] = []
        var strokeIndex = 0
        var inactiveSince: TimeInterval?
        var lastCheckpoint = last
        var lastPublish = last
        var lastWithheldMessage: String?
        var loggedMissingWindow = false

        snapshot.phase = .running
        publish()

        while true {
            try checkStop()
            let now = clock.now()
            let dt = max(0, now - last)
            last = now

            // 1. Target still exists?
            let status = environment.status(of: target)
            if status == .terminated {
                log(.error, "\(target.name) quit. All automation stopped.")
                return .targetTerminated
            }

            // 2. User pause: no events. Losing focus to MotionLab while paused is expected.
            if userPaused {
                inactiveSince = nil
                stroke.removeAll()
                if snapshot.phase != .paused(.user) {
                    snapshot.phase = .paused(.user)
                    snapshot.focusGraceRemaining = nil
                    publish()
                }
                try await clock.sleep(seconds: 0.05)
                continue
            }
            if resumeRequested {
                resumeRequested = false
                guard try await ensureFrontmost(target, timeout: policy.activationTimeout) else {
                    log(.error, "\(target.name) did not become active after resume.")
                    return .targetLost
                }
                last = clock.now()
                nextMouseAt = last
                nextKeyAt = last + min(0.5, profile.keyboard.interval)
                snapshot.phase = .running
                publish(message: "Resumed.")
                continue
            }

            // 3. Target must be frontmost. Otherwise suspend immediately and end after the grace period.
            guard case .frontmost(let window) = status else {
                if inactiveSince == nil {
                    inactiveSince = now
                    stroke.removeAll()
                    log(.warning, "\(target.name) is no longer the active application. Events suspended.")
                }
                let away = now - (inactiveSince ?? now)
                if away >= policy.focusLossGracePeriod {
                    log(.error, "\(target.name) did not return to the foreground. Session stopped.")
                    return .targetLost
                }
                snapshot.phase = .paused(.targetInactive)
                snapshot.focusGraceRemaining = policy.focusLossGracePeriod - away
                if now - lastPublish >= 0.1 { publish(); lastPublish = now }
                try await clock.sleep(seconds: min(0.05, max(0.005, policy.focusLossGracePeriod - away)))
                continue
            }
            if inactiveSince != nil {
                inactiveSince = nil
                snapshot.focusGraceRemaining = nil
                nextMouseAt = now
                log(.info, "\(target.name) is active again. Events resumed.")
            }
            if snapshot.phase != .running {
                snapshot.phase = .running
                publish()
            }

            // 4. Session time.
            snapshot.activeElapsed += dt
            if snapshot.activeElapsed >= profile.schedule.sessionDuration {
                snapshot.activeElapsed = profile.schedule.sessionDuration
                return .completed
            }

            // 5. Pointer movement, confined to the target's front window.
            if profile.mouse.isEnabled {
                if let window, window.width >= 1, window.height >= 1 {
                    let bounds = MotionPathGenerator.movementBounds(window: window, inset: profile.mouse.edgeInset)
                    if strokeIndex < stroke.count {
                        let point = stroke[strokeIndex]
                        strokeIndex += 1
                        if window.insetBy(dx: -0.5, dy: -0.5).contains(point) {
                            try sink.moveMouse(to: point)
                            snapshot.counters.mouseEvents += 1
                            snapshot.runCounters.mouseEvents += 1
                        } else {
                            // The window moved or shrank: abandon this movement and plan a new one.
                            stroke.removeAll()
                            strokeIndex = 0
                        }
                        if strokeIndex >= stroke.count {
                            nextMouseAt = now + profile.mouse.interval
                        }
                    } else if now >= nextMouseAt {
                        let current = environment.cursorPosition() ?? CGPoint(x: bounds.midX, y: bounds.midY)
                        let start = MotionPathGenerator.clamp(current, to: bounds)
                        let end = MotionPathGenerator.randomPoint(in: bounds, using: &rng)
                        stroke = MotionPathGenerator.path(from: start, to: end, pattern: profile.mouse.pattern,
                                                          duration: profile.mouse.movementDuration,
                                                          stepRate: 1 / tick, bounds: bounds, using: &rng)
                        strokeIndex = 0
                    }
                } else if !loggedMissingWindow {
                    loggedMissingWindow = true
                    log(.warning, "\(target.name) has no visible window. Pointer movement skipped until one appears.")
                }
            }

            // 6. Keystrokes, only into a safe, focused element of the target.
            if profile.keyboard.isEnabled, now >= nextKeyAt {
                nextKeyAt = now + profile.keyboard.interval
                let focus = environment.focus(in: target)
                switch KeyboardFocusPolicy.decide(focus, requireTextInput: profile.keyboard.requireTextInputFocus) {
                case .deliver:
                    if let keystroke = planner.next() {
                        try sink.type(keystroke, targetPID: target.processIdentifier)
                        snapshot.counters.keyboardEvents += 1
                        snapshot.runCounters.keyboardEvents += 1
                    }
                    lastWithheldMessage = nil
                case .withhold(let message):
                    snapshot.counters.blockedKeystrokes += 1
                    snapshot.runCounters.blockedKeystrokes += 1
                    if lastWithheldMessage != message {
                        lastWithheldMessage = message
                        log(.warning, message)
                    }
                }
            }

            // 7. Periodic checkpoint (keeps history accurate after a crash) and permission re-check.
            if now - lastCheckpoint >= checkpointInterval {
                lastCheckpoint = now
                try? recorder?.sessionCheckpoint(id: snapshot.sessionID ?? UUID(), duration: snapshot.activeElapsed,
                                                 counters: snapshot.counters)
                guard environment.isInputPermissionGranted() else { throw AutomationError.permissionDenied }
            }
            if now - lastPublish >= 0.1 {
                lastPublish = now
                publish()
            }
            try await clock.sleep(seconds: tick)
        }
    }

    // MARK: - Helpers

    private func ensureFrontmost(_ target: TargetApplication, timeout: TimeInterval) async throws -> Bool {
        if case .frontmost = environment.status(of: target) { return true }
        _ = await environment.activate(target)
        let deadline = clock.now() + timeout
        while clock.now() < deadline {
            try checkStop()
            switch environment.status(of: target) {
            case .frontmost: return true
            case .terminated: return false
            case .inactive: break
            }
            try await clock.sleep(seconds: 0.05)
        }
        if case .frontmost = environment.status(of: target) { return true }
        return false
    }

    private func checkStop() throws {
        if killSwitch.isTripped || Task.isCancelled { throw CancellationError() }
    }

    private func resolvedStopReason() -> EndReason {
        requestedEnd ?? (killSwitch.isTripped ? .emergencyStop : .userStopped)
    }

    private func log(_ level: LogLevel, _ message: String) {
        if let sessionID = snapshot.sessionID {
            try? recorder?.log(sessionID: sessionID, level: level, message: message, at: Date())
        }
        publish(message: message, level: level)
    }

    private func publish(message: String? = nil, level: LogLevel = .info) {
        if let message {
            snapshot.lastMessage = message
            snapshot.lastMessageLevel = level
            snapshot.messageSequence += 1
        }
        continuation.yield(snapshot)
    }
}
