import Foundation

/// The kinds of input the Diagnostics Lab generates and captures.
public enum DiagnosticEventKind: String, Codable, CaseIterable, Identifiable, Comparable, Sendable {
    case mouseMove
    case mouseClick
    case scroll
    case keyboard

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .mouseMove: "Mouse move"
        case .mouseClick: "Click"
        case .scroll: "Scroll"
        case .keyboard: "Keyboard"
        }
    }

    public var systemImage: String {
        switch self {
        case .mouseMove: "cursorarrow.motionlines"
        case .mouseClick: "cursorarrow.click"
        case .scroll: "scroll"
        case .keyboard: "keyboard"
        }
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        allCases.firstIndex(of: lhs)! < allCases.firstIndex(of: rhs)!
    }
}

/// What happened when the engine tried to generate an event.
public enum GeneratedEventStatus: String, Codable, Sendable {
    /// Handed to the operating system.
    case posted
    /// Withheld by a safety check (for example the Test Window was not the active window).
    case rejected
    /// The operating system refused the event or it could not be created.
    case failed
}

/// Why a generated event was not delivered to macOS.
public enum DiagnosticRejectReason: String, Codable, CaseIterable, Sendable {
    case windowInactive
    case windowClosed
    case obstructed
    case emergencyStop
    case permissionDenied
    /// macOS refused the event (status `failed`).
    case postFailed

    public var displayName: String {
        switch self {
        case .windowInactive: "Test Window inactive"
        case .windowClosed: "Test Window closed"
        case .obstructed: "Window covered"
        case .emergencyStop: "Emergency stop"
        case .permissionDenied: "Permission denied"
        case .postFailed: "Refused by macOS"
        }
    }
}

/// Something that happened to the Test Window or to MotionLab's permission during a session.
public enum DiagnosticSessionEventKind: String, Codable, CaseIterable, Sendable {
    case focusLost
    case focusRegained
    case windowClosed
    case permissionLost
    case permissionRestored

    public var displayName: String {
        switch self {
        case .focusLost: "Test Window lost focus"
        case .focusRegained: "Test Window regained focus"
        case .windowClosed: "Test Window closed"
        case .permissionLost: "Accessibility permission lost"
        case .permissionRestored: "Accessibility permission restored"
        }
    }

    public var isFocusChange: Bool { self == .focusLost || self == .focusRegained || self == .windowClosed }
    public var isPermissionFailure: Bool { self == .permissionLost }
}

/// A row in `diag_session_events`.
public struct DiagnosticSessionEvent: Identifiable, Hashable, Sendable {
    public var id: Int
    public var sessionID: UUID
    public var timestamp: Date
    public var kind: DiagnosticSessionEventKind
    public var detail: String

    public init(id: Int = 0, sessionID: UUID, timestamp: Date, kind: DiagnosticSessionEventKind, detail: String = "") {
        self.id = id
        self.sessionID = sessionID
        self.timestamp = timestamp
        self.kind = kind
        self.detail = detail
    }
}

/// How a received event was identified.
public enum ReceivedEventSource: String, Codable, Sendable {
    /// Carried a Diagnostics Lab tag, so it can be matched to a generated event exactly.
    case taggedSynthetic
    /// Carried no tag: physical input, or an event whose tag was lost on the way.
    case untagged
}

/// Why a diagnostics session ended.
public enum DiagnosticOutcome: String, Codable, CaseIterable, Sendable {
    case completed
    case stopped
    case emergencyStop
    case testWindowClosed
    case testWindowInactive
    case permissionDenied
    case error
    case appTerminated
    case crashRecovered

    public var displayName: String {
        switch self {
        case .completed: "Completed"
        case .stopped: "Stopped"
        case .emergencyStop: "Emergency stop"
        case .testWindowClosed: "Test Window closed"
        case .testWindowInactive: "Test Window inactive"
        case .permissionDenied: "Permission denied"
        case .error: "Error"
        case .appTerminated: "App quit"
        case .crashRecovered: "Interrupted"
        }
    }

    public var isInterruption: Bool { self != .completed }
}

/// What a diagnostics session generates.
public struct DiagnosticPlan: Codable, Hashable, Sendable {
    public static let durationRange: ClosedRange<Double> = 5...600
    public static let rateRange: ClosedRange<Double> = 1...60
    public static let settleRange: ClosedRange<Double> = 0...5

    /// Seconds of generation.
    public var duration: Double
    /// Events generated per second, across all enabled kinds.
    public var eventsPerSecond: Double
    public var kinds: Set<DiagnosticEventKind>
    /// Seconds to keep listening after generation ends, so late events are not counted as missing.
    public var settleTime: Double

    public init(duration: Double = 20, eventsPerSecond: Double = 10,
                kinds: Set<DiagnosticEventKind> = Set(DiagnosticEventKind.allCases), settleTime: Double = 1) {
        self.duration = duration
        self.eventsPerSecond = eventsPerSecond
        self.kinds = kinds
        self.settleTime = settleTime
    }

    /// Enabled kinds in a stable order; the engine cycles through them.
    public var orderedKinds: [DiagnosticEventKind] { kinds.sorted() }

    public var expectedEventCount: Int { Int((duration * eventsPerSecond).rounded(.down)) }

    public func clamped() -> DiagnosticPlan {
        var copy = self
        copy.duration = min(max(duration, Self.durationRange.lowerBound), Self.durationRange.upperBound)
        copy.eventsPerSecond = min(max(eventsPerSecond, Self.rateRange.lowerBound), Self.rateRange.upperBound)
        copy.settleTime = min(max(settleTime, Self.settleRange.lowerBound), Self.settleRange.upperBound)
        return copy
    }

    public var validationIssues: [String] {
        var issues: [String] = []
        if kinds.isEmpty { issues.append("Select at least one event type.") }
        if !duration.isFinite || !Self.durationRange.contains(duration) {
            issues.append("Duration must be between 5 seconds and 10 minutes.")
        }
        if !eventsPerSecond.isFinite || !Self.rateRange.contains(eventsPerSecond) {
            issues.append("Rate must be between 1 and 60 events per second.")
        }
        return issues
    }
}

/// One entry in the generated-event log.
public struct GeneratedEventRecord: Identifiable, Hashable, Sendable {
    public var sessionID: UUID
    public var sequence: Int
    public var kind: DiagnosticEventKind
    public var timestamp: Date
    public var source: String
    public var target: String
    public var status: GeneratedEventStatus
    public var errorMessage: String?
    public var x: Double?
    public var y: Double?
    /// When macOS accepted the event (posted events only). Nil for rows from before schema version 3.
    public var dispatchedAt: Date?
    /// Why the event was not delivered (rejected and failed events).
    public var reason: DiagnosticRejectReason?

    public var id: Int { sequence }

    public init(sessionID: UUID, sequence: Int, kind: DiagnosticEventKind, timestamp: Date,
                source: String = DiagnosticsEngine.sourceName, target: String, status: GeneratedEventStatus,
                errorMessage: String? = nil, x: Double? = nil, y: Double? = nil,
                dispatchedAt: Date? = nil, reason: DiagnosticRejectReason? = nil) {
        self.dispatchedAt = dispatchedAt
        self.reason = reason
        self.sessionID = sessionID
        self.sequence = sequence
        self.kind = kind
        self.timestamp = timestamp
        self.source = source
        self.target = target
        self.status = status
        self.errorMessage = errorMessage
        self.x = x
        self.y = y
    }
}

/// One entry in the received-event log: what the Test Window actually observed.
public struct ReceivedEventRecord: Identifiable, Hashable, Sendable {
    public var id: Int
    public var sessionID: UUID
    public var kind: DiagnosticEventKind
    public var timestamp: Date
    /// The generated sequence number recovered from the event's tag, if it had one.
    public var sequence: Int?
    public var source: ReceivedEventSource
    public var detail: String

    public init(id: Int = 0, sessionID: UUID, kind: DiagnosticEventKind, timestamp: Date, sequence: Int?,
                source: ReceivedEventSource, detail: String) {
        self.id = id
        self.sessionID = sessionID
        self.kind = kind
        self.timestamp = timestamp
        self.sequence = sequence
        self.source = source
        self.detail = detail
    }
}

/// A row in `diag_sessions`.
public struct DiagnosticSessionRecord: Identifiable, Hashable, Sendable {
    public var id: UUID
    public var startedAt: Date
    public var endedAt: Date?
    public var outcome: DiagnosticOutcome?
    public var plan: DiagnosticPlan
    public var targetName: String
    public var errorMessage: String?

    public init(id: UUID = UUID(), startedAt: Date, endedAt: Date? = nil, outcome: DiagnosticOutcome? = nil,
                plan: DiagnosticPlan, targetName: String, errorMessage: String? = nil) {
        self.id = id
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.outcome = outcome
        self.plan = plan
        self.targetName = targetName
        self.errorMessage = errorMessage
    }

    public var duration: TimeInterval? { endedAt.map { $0.timeIntervalSince(startedAt) } }
}

/// A session with headline counts, for the history table.
public struct DiagnosticSessionSummary: Identifiable, Hashable, Sendable {
    public var session: DiagnosticSessionRecord
    public var generated: Int
    public var posted: Int
    public var rejected: Int
    public var failed: Int
    public var received: Int
    /// Posted events that were received with their tag.
    public var delivered: Int

    public var id: UUID { session.id }
    public var deliveryRate: Double? { posted > 0 ? Double(delivered) / Double(posted) : nil }
}

/// Tags written into every generated event's user-data field, so a received event can be
/// matched to the exact generated event it came from.
///
/// Layout: the high 32 bits are "MLDG", the low 32 bits are the sequence number.
public enum DiagnosticTag {
    public static let magic: Int64 = 0x4D4C_4447

    public static func encode(_ sequence: Int) -> Int64 {
        (magic << 32) | (Int64(sequence) & 0xFFFF_FFFF)
    }

    public static func decode(_ value: Int64) -> Int? {
        guard value >> 32 == magic else { return nil }
        return Int(value & 0xFFFF_FFFF)
    }
}

/// An event observed by the Test Window, before it is attributed to a session.
public struct CapturedEvent: Hashable, Sendable {
    public var kind: DiagnosticEventKind
    public var timestamp: Date
    /// The raw user-data value of the event (0 when there is none).
    public var tag: Int64
    public var detail: String

    public init(kind: DiagnosticEventKind, timestamp: Date, tag: Int64, detail: String) {
        self.kind = kind
        self.timestamp = timestamp
        self.tag = tag
        self.detail = detail
    }

    public var sequence: Int? { DiagnosticTag.decode(tag) }
}
