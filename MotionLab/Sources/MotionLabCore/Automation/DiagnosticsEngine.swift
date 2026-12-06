import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// The state of MotionLab's own Test Window, the only place diagnostics events are sent.
public enum DiagnosticTargetState: Equatable, Sendable {
    /// Open and the active (key) window. `captureArea` is in global display coordinates
    /// (origin top-left), already inset so events land inside it.
    case ready(captureArea: CGRect)
    /// Open but not the active window, or MotionLab is not the frontmost app.
    case inactive
    case closed
}

/// Reports where the Test Window is. Implemented by the macOS app; faked in tests.
public protocol DiagnosticTargetProbe: Sendable {
    var targetName: String { get }
    func isInputPermissionGranted() -> Bool
    func targetState() -> DiagnosticTargetState
    /// Brings the Test Window to the front if it is open. Never opens it.
    func activateTestWindow() async -> Bool
}

/// One event the engine asks the sink to post.
public struct DiagnosticEventRequest: Equatable, Sendable {
    public var kind: DiagnosticEventKind
    public var sequence: Int
    public var x: Double
    public var y: Double
    public var scrollDelta: Int
    public var text: String

    /// The value to write into the event's user-data field.
    public var tag: Int64 { DiagnosticTag.encode(sequence) }
}

/// Posts diagnostics events. The macOS implementation only ever addresses MotionLab itself.
public protocol DiagnosticEventSink: Sendable {
    func post(_ request: DiagnosticEventRequest) throws
}

/// Used where no Test Window exists (Linux, tests that do not exercise diagnostics).
public struct UnavailableDiagnosticProbe: DiagnosticTargetProbe {
    public init() {}
    public var targetName: String { "MotionLab Test Window" }
    public func isInputPermissionGranted() -> Bool { false }
    public func targetState() -> DiagnosticTargetState { .closed }
    public func activateTestWindow() async -> Bool { false }
}

public struct UnavailableDiagnosticSink: DiagnosticEventSink {
    public init() {}
    public func post(_ request: DiagnosticEventRequest) throws {
        throw DiagnosticsError.testWindowUnavailable
    }
}

public enum DiagnosticsPhase: String, Equatable, Sendable {
    case idle
    case starting
    case generating
    /// Generation has ended; still listening for late events.
    case settling

    public var label: String {
        switch self {
        case .idle: "Idle"
        case .starting: "Starting"
        case .generating: "Generating"
        case .settling: "Collecting late events"
        }
    }
}

/// What the diagnostics engine is doing, published after every change.
public struct DiagnosticsSnapshot: Equatable, Sendable {
    public var phase: DiagnosticsPhase = .idle
    public var sessionID: UUID?
    public var startedAt: Date?
    public var plan: DiagnosticPlan?
    public var generated = 0
    public var posted = 0
    public var rejected = 0
    public var failed = 0
    public var lastGeneratedAt: Date?
    public var lastOutcome: DiagnosticOutcome?
    public var lastMessage: String?

    public init() {}

    public var isActive: Bool { phase != .idle }
}

public enum DiagnosticsError: Error, LocalizedError, Equatable {
    case alreadyRunning
    case invalidPlan(String)
    case permissionDenied
    case testWindowUnavailable
    /// Thrown by a sink when another window covers the event position. Recorded as rejected.
    case obstructed

    public var errorDescription: String? {
        switch self {
        case .alreadyRunning: "A diagnostics session is already running."
        case .invalidPlan(let issue): issue
        case .permissionDenied: "Grant Accessibility permission in Settings."
        case .testWindowUnavailable: "Open the Test Window and keep it in front."
        case .obstructed: "Another window covers the Test Window at the event position."
        }
    }
}

/// Generates tagged events into the Test Window at a fixed rate and records each one in the
/// generated-event log. It never sees the received events: those are captured by the Test
/// Window and logged separately, so the two logs are independent.
public actor DiagnosticsEngine {
    public static let sourceName = "MotionLab Diagnostics"
    private static let keyboardCharacters = Array("abcdefghijklmnopqrstuvwxyz")

    public nonisolated let killSwitch = KillSwitch()
    public nonisolated let updates: AsyncStream<DiagnosticsSnapshot>
    private let continuation: AsyncStream<DiagnosticsSnapshot>.Continuation

    private let probe: any DiagnosticTargetProbe
    private let sink: any DiagnosticEventSink
    private let clock: any AutomationClock
    private let recorder: any DiagnosticsRecorder
    private let inactiveGracePeriod: TimeInterval
    private let activeSession = SessionBox()

    private var snapshot = DiagnosticsSnapshot()
    private var runTask: Task<Void, Never>?
    private var stopOutcome: DiagnosticOutcome?

    public init(probe: any DiagnosticTargetProbe, sink: any DiagnosticEventSink, clock: any AutomationClock = SystemClock(),
                recorder: any DiagnosticsRecorder, inactiveGracePeriod: TimeInterval = 5) {
        self.probe = probe
        self.sink = sink
        self.clock = clock
        self.recorder = recorder
        self.inactiveGracePeriod = inactiveGracePeriod
        let (stream, continuation) = AsyncStream.makeStream(of: DiagnosticsSnapshot.self,
                                                            bufferingPolicy: .bufferingNewest(64))
        updates = stream
        self.continuation = continuation
    }

    deinit {
        continuation.finish()
    }

    /// The session currently accepting received events, readable from any thread.
    /// Set before the first event is posted and cleared after the settle period.
    public nonisolated var activeSessionID: UUID? { activeSession.value }

    public var currentSnapshot: DiagnosticsSnapshot { snapshot }

    // MARK: - Control

    /// Starts a finite session. Returns its id.
    @discardableResult
    public func start(plan requested: DiagnosticPlan) async throws -> UUID {
        guard snapshot.phase == .idle, runTask == nil else { throw DiagnosticsError.alreadyRunning }
        if let issue = requested.validationIssues.first { throw DiagnosticsError.invalidPlan(issue) }
        let plan = requested.clamped()
        guard probe.isInputPermissionGranted() else { throw DiagnosticsError.permissionDenied }

        snapshot.phase = .starting
        publish()
        if probe.targetState() == .inactive {
            _ = await probe.activateTestWindow()
            try? await clock.sleep(seconds: 0.2)
        }
        guard case .ready = probe.targetState() else {
            snapshot.phase = .idle
            publish()
            throw DiagnosticsError.testWindowUnavailable
        }

        let session = DiagnosticSessionRecord(startedAt: Date(), plan: plan, targetName: probe.targetName)
        do {
            try recorder.sessionStarted(session)
        } catch {
            snapshot.phase = .idle
            publish()
            throw error
        }
        killSwitch.reset()
        stopOutcome = nil
        activeSession.value = session.id

        var fresh = DiagnosticsSnapshot()
        fresh.phase = .generating
        fresh.sessionID = session.id
        fresh.startedAt = session.startedAt
        fresh.plan = plan
        fresh.lastOutcome = snapshot.lastOutcome
        fresh.lastMessage = "Generating \(plan.orderedKinds.map(\.displayName).joined(separator: ", ")) events."
        snapshot = fresh
        publish()

        runTask = Task { [weak self] in
            await self?.run(session: session, plan: plan)
        }
        return session.id
    }

    /// Ends generation early. Late events are still collected for the settle period.
    public func stop() {
        guard runTask != nil, stopOutcome == nil else { return }
        stopOutcome = .stopped
        runTask?.cancel()
    }

    /// Stops generating immediately, from any thread. Checked before every single event.
    public nonisolated func emergencyStop() {
        killSwitch.trip()
        Task { await self.cancelAfterEmergency() }
    }

    /// Records the session as ended because MotionLab is quitting. Synchronous on purpose.
    public nonisolated func terminate(sessionID: UUID) {
        killSwitch.trip()
        activeSession.value = nil
        try? recorder.sessionFinished(id: sessionID, endedAt: Date(), outcome: .appTerminated, errorMessage: nil)
    }

    public func waitUntilIdle() async {
        await runTask?.value
    }

    private func cancelAfterEmergency() {
        guard runTask != nil else { return }
        if stopOutcome == nil { stopOutcome = .emergencyStop }
        runTask?.cancel()
    }

    // MARK: - Run loop

    private func run(session: DiagnosticSessionRecord, plan: DiagnosticPlan) async {
        let kinds = plan.orderedKinds
        let interval = 1 / plan.eventsPerSecond
        let start = clock.now()
        var nextTick = 0.0
        var sequence = 0
        var inactiveSince: TimeInterval?
        var outcome = DiagnosticOutcome.completed
        var errorMessage: String?
        var random = SeededRandomGenerator(seed: UInt64(truncatingIfNeeded: session.id.hashValue))

        generation: while true {
            if killSwitch.isTripped {
                outcome = stopOutcome ?? .emergencyStop
                break
            }
            if Task.isCancelled {
                outcome = stopOutcome ?? .stopped
                break
            }
            let elapsed = clock.now() - start
            if elapsed >= plan.duration { break }

            sequence += 1
            let kind = kinds[(sequence - 1) % kinds.count]
            switch probe.targetState() {
            case .closed:
                record(session, sequence, kind, status: .rejected, error: "The Test Window was closed.")
                outcome = .testWindowClosed
                break generation
            case .inactive:
                record(session, sequence, kind, status: .rejected, error: "The Test Window was not the active window.")
                let since = inactiveSince ?? clock.now()
                inactiveSince = since
                if clock.now() - since >= inactiveGracePeriod {
                    outcome = .testWindowInactive
                    break generation
                }
            case .ready(let area):
                inactiveSince = nil
                let request = makeRequest(kind: kind, sequence: sequence, area: area, using: &random)
                guard !killSwitch.isTripped else {
                    record(session, sequence, kind, status: .rejected, error: "Emergency stop.")
                    outcome = stopOutcome ?? .emergencyStop
                    break generation
                }
                do {
                    try sink.post(request)
                    record(session, sequence, kind, status: .posted, x: request.x, y: request.y)
                } catch DiagnosticsError.obstructed {
                    record(session, sequence, kind, status: .rejected,
                           error: DiagnosticsError.obstructed.localizedDescription, x: request.x, y: request.y)
                } catch {
                    record(session, sequence, kind, status: .failed, error: error.localizedDescription,
                           x: request.x, y: request.y)
                    if !probe.isInputPermissionGranted() {
                        outcome = .permissionDenied
                        errorMessage = "Accessibility permission was revoked."
                        break generation
                    }
                }
            }

            nextTick += interval
            do {
                try await clock.sleep(seconds: max(0, start + nextTick - clock.now()))
            } catch {
                outcome = killSwitch.isTripped ? (stopOutcome ?? .emergencyStop) : (stopOutcome ?? .stopped)
                break
            }
        }

        // Keep listening briefly so events still in the system's queues are not counted as missing.
        if outcome != .emergencyStop, plan.settleTime > 0 {
            snapshot.phase = .settling
            snapshot.lastMessage = "Collecting late events."
            publish()
            let settleStart = clock.now()
            while clock.now() - settleStart < plan.settleTime, !killSwitch.isTripped {
                // Not cancellable: stop() during the settle period should still collect late events.
                try? await clock.sleep(seconds: min(0.05, plan.settleTime))
            }
        }

        activeSession.value = nil
        do {
            try recorder.sessionFinished(id: session.id, endedAt: Date(), outcome: outcome, errorMessage: errorMessage)
        } catch {
            snapshot.lastMessage = "Could not save the session: \(error.localizedDescription)"
        }
        snapshot.phase = .idle
        snapshot.lastOutcome = outcome
        snapshot.lastMessage = "Session ended: \(outcome.displayName)."
        publish()
        runTask = nil
    }

    private func makeRequest(kind: DiagnosticEventKind, sequence: Int, area: CGRect,
                             using random: inout SeededRandomGenerator) -> DiagnosticEventRequest {
        let inset = area.insetBy(dx: min(10, area.width / 4), dy: min(10, area.height / 4))
        let x = Double.random(in: Double(inset.minX)...Double(max(inset.minX, inset.maxX)), using: &random)
        let y = Double.random(in: Double(inset.minY)...Double(max(inset.minY, inset.maxY)), using: &random)
        let character = Self.keyboardCharacters[(sequence - 1) % Self.keyboardCharacters.count]
        return DiagnosticEventRequest(kind: kind, sequence: sequence, x: x, y: y,
                                      scrollDelta: sequence % 2 == 0 ? 1 : -1, text: String(character))
    }

    private func record(_ session: DiagnosticSessionRecord, _ sequence: Int, _ kind: DiagnosticEventKind,
                        status: GeneratedEventStatus, error: String? = nil, x: Double? = nil, y: Double? = nil) {
        let now = Date()
        let event = GeneratedEventRecord(sessionID: session.id, sequence: sequence, kind: kind, timestamp: now,
                                         target: session.targetName, status: status, errorMessage: error, x: x, y: y)
        do {
            try recorder.recordGenerated(event)
        } catch {
            snapshot.lastMessage = "Could not save event \(sequence): \(error.localizedDescription)"
        }
        snapshot.generated += 1
        switch status {
        case .posted: snapshot.posted += 1
        case .rejected: snapshot.rejected += 1
        case .failed: snapshot.failed += 1
        }
        snapshot.lastGeneratedAt = now
        publish()
    }

    private func publish() {
        continuation.yield(snapshot)
    }
}

/// A lock-protected optional session id.
private final class SessionBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: UUID?

    var value: UUID? {
        get { lock.lock(); defer { lock.unlock() }; return _value }
        set { lock.lock(); _value = newValue; lock.unlock() }
    }
}
