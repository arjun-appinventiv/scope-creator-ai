import Foundation

public enum PauseReason: Equatable, Sendable {
    /// The user pressed Pause.
    case user
    /// The target application is no longer frontmost. Events are suspended while the
    /// focus-loss grace period runs; the session ends if focus does not return in time.
    case targetInactive
}

public enum EnginePhase: Equatable, Sendable {
    case idle
    /// Activating the target and waiting for it to become frontmost.
    case starting
    case running
    case paused(PauseReason)
    /// Waiting out the configured pause between two sessions of the same run.
    case betweenSessions

    /// The three-state status shown on the dashboard.
    public var statusLabel: String {
        switch self {
        case .idle: "Idle"
        case .starting, .running, .betweenSessions: "Running"
        case .paused: "Paused"
        }
    }

    public var detailLabel: String {
        switch self {
        case .idle: "Idle"
        case .starting: "Starting: activating target"
        case .running: "Running"
        case .paused(.user): "Paused"
        case .paused(.targetInactive): "Paused: target not frontmost"
        case .betweenSessions: "Waiting for next session"
        }
    }

    public var isActive: Bool { self != .idle }

    public var isPaused: Bool {
        if case .paused = self { return true }
        return false
    }
}

/// Everything the UI needs to render the engine's state. Published on every meaningful change.
public struct EngineSnapshot: Equatable, Sendable {
    public var phase: EnginePhase
    public var profileID: UUID?
    public var profileName: String?
    public var target: TargetApplication?
    public var sessionID: UUID?
    public var sessionIndex: Int
    public var sessionCount: Int
    public var sessionStartedAt: Date?
    public var sessionDuration: TimeInterval
    /// Active seconds in the current session.
    public var activeElapsed: TimeInterval
    /// Counters for the current session.
    public var counters: SessionCounters
    /// Counters accumulated over every session of the current run.
    public var runCounters: SessionCounters
    public var nextSessionAt: Date?
    /// Seconds left before the session ends because the target lost focus.
    public var focusGraceRemaining: TimeInterval?
    public var lastMessage: String?
    public var lastMessageLevel: LogLevel
    /// Incremented whenever `lastMessage` changes, so observers can detect repeats.
    public var messageSequence: Int
    public var lastEndReason: EndReason?

    public init() {
        phase = .idle
        sessionIndex = 0
        sessionCount = 0
        sessionDuration = 0
        activeElapsed = 0
        counters = SessionCounters()
        runCounters = SessionCounters()
        lastMessageLevel = .info
        messageSequence = 0
    }

    public static let idle = EngineSnapshot()

    public var progress: Double {
        guard sessionDuration > 0 else { return 0 }
        return min(1, activeElapsed / sessionDuration)
    }
}

/// Safety parameters that come from Settings rather than from a profile.
public struct SafetyPolicy: Hashable, Sendable {
    /// Seconds the target may stay in the background before the session is ended.
    /// Zero means strict mode: the session ends the moment the target loses focus.
    public var focusLossGracePeriod: TimeInterval
    /// Seconds to wait for the target to become frontmost when a session starts or resumes.
    public var activationTimeout: TimeInterval

    public init(focusLossGracePeriod: TimeInterval = 10, activationTimeout: TimeInterval = 5) {
        self.focusLossGracePeriod = max(0, focusLossGracePeriod)
        self.activationTimeout = max(0.1, activationTimeout)
    }
}
