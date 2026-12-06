import Foundation

/// The application the user explicitly authorised MotionLab to send events to.
public struct TargetApplication: Hashable, Identifiable, Sendable {
    public var processIdentifier: Int32
    public var bundleIdentifier: String?
    public var name: String

    public var id: Int32 { processIdentifier }

    public init(processIdentifier: Int32, bundleIdentifier: String?, name: String) {
        self.processIdentifier = processIdentifier
        self.bundleIdentifier = bundleIdentifier
        self.name = name
    }

    public var descriptor: TargetDescriptor? {
        bundleIdentifier.map { TargetDescriptor(bundleIdentifier: $0, name: name) }
    }
}

/// Why a session ended. Persisted by raw value, so never rename cases.
public enum EndReason: String, Codable, CaseIterable, Sendable {
    case completed
    case userStopped
    case emergencyStop
    case targetLost
    case targetTerminated
    case permissionDenied
    case appTerminated
    case error
    case crashRecovered

    public var displayName: String {
        switch self {
        case .completed: "Completed"
        case .userStopped: "Stopped by user"
        case .emergencyStop: "Emergency stop"
        case .targetLost: "Target lost focus"
        case .targetTerminated: "Target quit"
        case .permissionDenied: "Permission denied"
        case .appTerminated: "MotionLab quit"
        case .error: "Error"
        case .crashRecovered: "Interrupted (recovered)"
        }
    }

    /// True for every outcome other than a normal completion or a deliberate user stop.
    public var isInterruption: Bool {
        switch self {
        case .completed, .userStopped: false
        default: true
        }
    }
}

public enum LogLevel: String, Codable, CaseIterable, Sendable {
    case info
    case warning
    case error
}

/// One automation session as stored in the activity history.
public struct SessionRecord: Hashable, Identifiable, Sendable {
    public var id: UUID
    public var profileID: UUID?
    public var profileName: String
    public var targetName: String
    public var targetBundleIdentifier: String?
    public var startedAt: Date
    public var endedAt: Date?
    /// Active seconds (excludes time spent paused).
    public var duration: TimeInterval
    public var counters: SessionCounters
    public var endReason: EndReason?
    public var errorMessage: String?

    public init(
        id: UUID = UUID(),
        profileID: UUID?,
        profileName: String,
        targetName: String,
        targetBundleIdentifier: String?,
        startedAt: Date,
        endedAt: Date? = nil,
        duration: TimeInterval = 0,
        counters: SessionCounters = SessionCounters(),
        endReason: EndReason? = nil,
        errorMessage: String? = nil
    ) {
        self.id = id
        self.profileID = profileID
        self.profileName = profileName
        self.targetName = targetName
        self.targetBundleIdentifier = targetBundleIdentifier
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.duration = duration
        self.counters = counters
        self.endReason = endReason
        self.errorMessage = errorMessage
    }

    public var isFinished: Bool { endedAt != nil }
}

/// Events generated during a session.
public struct SessionCounters: Hashable, Sendable {
    /// Synthetic pointer events posted.
    public var mouseEvents: Int
    /// Synthetic keystrokes posted (each keystroke is a key-down/key-up pair).
    public var keyboardEvents: Int
    /// Keystrokes withheld by the focus guard (password field, wrong element, secure input).
    public var blockedKeystrokes: Int

    public init(mouseEvents: Int = 0, keyboardEvents: Int = 0, blockedKeystrokes: Int = 0) {
        self.mouseEvents = mouseEvents
        self.keyboardEvents = keyboardEvents
        self.blockedKeystrokes = blockedKeystrokes
    }
}

/// A line in a session's error and interruption log.
public struct SessionLogEntry: Hashable, Identifiable, Sendable {
    public var id: Int64
    public var sessionID: UUID
    public var timestamp: Date
    public var level: LogLevel
    public var message: String

    public init(id: Int64, sessionID: UUID, timestamp: Date, level: LogLevel, message: String) {
        self.id = id
        self.sessionID = sessionID
        self.timestamp = timestamp
        self.level = level
        self.message = message
    }
}

/// Lifetime totals shown on the dashboard. Only finished sessions are counted.
public struct HistorySummary: Hashable, Sendable {
    public var totalSessions: Int
    public var completedSessions: Int
    public var interruptedSessions: Int
    public var totalMouseEvents: Int
    public var totalKeyboardEvents: Int
    public var totalActiveTime: TimeInterval

    public init(
        totalSessions: Int = 0,
        completedSessions: Int = 0,
        interruptedSessions: Int = 0,
        totalMouseEvents: Int = 0,
        totalKeyboardEvents: Int = 0,
        totalActiveTime: TimeInterval = 0
    ) {
        self.totalSessions = totalSessions
        self.completedSessions = completedSessions
        self.interruptedSessions = interruptedSessions
        self.totalMouseEvents = totalMouseEvents
        self.totalKeyboardEvents = totalKeyboardEvents
        self.totalActiveTime = totalActiveTime
    }
}
