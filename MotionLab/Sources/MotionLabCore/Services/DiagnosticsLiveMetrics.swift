import Foundation

/// High-resolution timestamps for diagnostics.
///
/// `Date()` follows the wall clock, which NTP can step backwards or forwards mid-session. Diagnostics
/// timestamps are instead a fixed wall-clock anchor plus the monotonic system uptime (nanosecond
/// source), so intervals between them are exact and never negative, while the values still read as
/// normal dates. Stored as SQLite REAL, they keep sub-microsecond resolution.
public enum DiagnosticTime {
    private static let anchor = Anchor()

    private struct Anchor: Sendable {
        let date = Date()
        let uptime = ProcessInfo.processInfo.systemUptime
    }

    public static func now() -> Date {
        anchor.date.addingTimeInterval(ProcessInfo.processInfo.systemUptime - anchor.uptime)
    }
}

/// Events per second over a sliding window, from cumulative counters sampled over time.
public struct LiveRateTracker: Sendable {
    public struct Counts: Equatable, Sendable {
        public var generated = 0
        public var dispatched = 0
        public var received = 0
        public var failures = 0
        public var receivedByKind: [DiagnosticEventKind: Int] = [:]
        public var dispatchedByKind: [DiagnosticEventKind: Int] = [:]

        public init(generated: Int = 0, dispatched: Int = 0, received: Int = 0, failures: Int = 0,
                    receivedByKind: [DiagnosticEventKind: Int] = [:],
                    dispatchedByKind: [DiagnosticEventKind: Int] = [:]) {
            self.generated = generated
            self.dispatched = dispatched
            self.received = received
            self.failures = failures
            self.receivedByKind = receivedByKind
            self.dispatchedByKind = dispatchedByKind
        }
    }

    public struct Rates: Equatable, Sendable {
        public var generated: Double = 0
        public var dispatched: Double = 0
        public var received: Double = 0
        public var failures: Double = 0
        public var receivedByKind: [DiagnosticEventKind: Double] = [:]
        public var dispatchedByKind: [DiagnosticEventKind: Double] = [:]

        public init() {}
    }

    public let window: TimeInterval
    private var samples: [(time: TimeInterval, counts: Counts)] = []

    public init(window: TimeInterval = 3) {
        self.window = window
    }

    public mutating func reset() {
        samples.removeAll()
    }

    /// Adds a sample of the cumulative counters at `time` (seconds, monotonic).
    public mutating func record(_ counts: Counts, at time: TimeInterval) {
        samples.append((time, counts))
        // Keep one sample older than the window so the rate always spans the full window.
        while samples.count > 2, let second = samples.dropFirst().first, time - second.time >= window {
            samples.removeFirst()
        }
    }

    /// Rates over the window, or zeros before there are two samples.
    public var rates: Rates {
        var rates = Rates()
        guard let first = samples.first, let last = samples.last, last.time > first.time else { return rates }
        let span = last.time - first.time
        func rate(_ a: Int, _ b: Int) -> Double { max(0, Double(b - a)) / span }
        rates.generated = rate(first.counts.generated, last.counts.generated)
        rates.dispatched = rate(first.counts.dispatched, last.counts.dispatched)
        rates.received = rate(first.counts.received, last.counts.received)
        rates.failures = rate(first.counts.failures, last.counts.failures)
        for kind in DiagnosticEventKind.allCases {
            rates.receivedByKind[kind] = rate(first.counts.receivedByKind[kind] ?? 0, last.counts.receivedByKind[kind] ?? 0)
            rates.dispatchedByKind[kind] = rate(first.counts.dispatchedByKind[kind] ?? 0,
                                                last.counts.dispatchedByKind[kind] ?? 0)
        }
        return rates
    }
}

/// One line of the live event monitor: either a generated or a received event.
public struct LiveMonitorEntry: Identifiable, Hashable, Sendable {
    public enum Direction: String, Sendable { case generated, received }

    public var id: String
    public var direction: Direction
    public var kind: DiagnosticEventKind
    public var timestamp: Date
    public var sequence: Int?
    /// "dispatched", "rejected: Window covered", "tagged", "untagged"...
    public var status: String
    public var isProblem: Bool

    public init(id: String, direction: Direction, kind: DiagnosticEventKind, timestamp: Date, sequence: Int?,
                status: String, isProblem: Bool) {
        self.id = id
        self.direction = direction
        self.kind = kind
        self.timestamp = timestamp
        self.sequence = sequence
        self.status = status
        self.isProblem = isProblem
    }

    public static func generated(_ event: GeneratedEventRecord) -> LiveMonitorEntry {
        let status: String
        switch event.status {
        case .posted: status = "dispatched"
        case .rejected: status = "rejected: " + (event.reason?.displayName ?? "unknown")
        case .failed: status = "failed: " + (event.reason?.displayName ?? "unknown")
        }
        return LiveMonitorEntry(id: "g\(event.sessionID.uuidString)-\(event.sequence)", direction: .generated,
                                kind: event.kind, timestamp: event.timestamp, sequence: event.sequence,
                                status: status, isProblem: event.status != .posted)
    }

    public static func received(_ event: ReceivedEventRecord) -> LiveMonitorEntry {
        LiveMonitorEntry(id: "r\(event.id)", direction: .received, kind: event.kind, timestamp: event.timestamp,
                         sequence: event.sequence, status: event.sequence == nil ? "untagged" : "tagged",
                         isProblem: false)
    }
}

/// One session's headline figures, side by side with others in the comparison view.
public struct DiagnosticSessionComparison: Identifiable, Hashable, Sendable {
    public var session: DiagnosticSessionRecord
    public var generated: Int
    public var dispatched: Int
    public var received: Int
    public var delivered: Int
    public var missing: Int
    public var rejected: Int
    public var failed: Int
    public var duplicates: Int
    public var deliveryRate: Double?
    public var meanLatencyMs: Double?
    public var p95LatencyMs: Double?
    public var meanDeliveryLatencyMs: Double?
    public var p95DeliveryLatencyMs: Double?
    public var focusChanges: Int
    public var permissionFailures: Int

    public var id: UUID { session.id }
    /// Posted but never received, plus withheld and refused: every event that did not arrive.
    public var dropped: Int { missing + rejected + failed }

    public init(session: DiagnosticSessionRecord, report: DiagnosticsReport) {
        self.session = session
        generated = report.generated
        dispatched = report.posted
        received = report.receivedTotal
        delivered = report.delivered
        missing = report.missing
        rejected = report.rejected
        failed = report.failed
        duplicates = report.duplicates
        deliveryRate = report.deliveryRate
        meanLatencyMs = report.meanLatencyMs
        p95LatencyMs = report.p95LatencyMs
        meanDeliveryLatencyMs = report.meanDeliveryLatencyMs
        p95DeliveryLatencyMs = report.p95DeliveryLatencyMs
        focusChanges = report.focusChanges
        permissionFailures = report.permissionFailures
    }
}
