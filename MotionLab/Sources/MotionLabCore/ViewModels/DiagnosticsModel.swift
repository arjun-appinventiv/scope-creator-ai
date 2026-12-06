import Foundation
import Observation

/// View model for the Diagnostics Lab and the Test Window.
@MainActor
@Observable
public final class DiagnosticsModel {
    public static let recentLimit = 100
    public static let refreshInterval: TimeInterval = 0.5

    @ObservationIgnored public let engine: DiagnosticsEngine
    @ObservationIgnored public let repository: DiagnosticsRepository
    @ObservationIgnored private let probe: any DiagnosticTargetProbe
    @ObservationIgnored private var updatesTask: Task<Void, Never>?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var pendingReceived: [ReceivedEventRecord] = []
    @ObservationIgnored private var nextLocalID = 1
    @ObservationIgnored private var isBootstrapped = false
    /// Extra reasons a session may not start (consent, automation running), supplied by `AppModel`.
    @ObservationIgnored public var externalBlocker: (@MainActor () -> String?)?

    /// The plan for the next session. Persisted on every change.
    public var plan = DiagnosticPlan() {
        didSet {
            guard plan != oldValue, isBootstrapped else { return }
            try? repository.savePlan(plan)
        }
    }
    public private(set) var snapshot = DiagnosticsSnapshot()
    /// Received events per kind for the current (or last) session, plus untagged input while idle.
    public private(set) var receivedCounts: [DiagnosticEventKind: Int] = [:]
    public private(set) var receivedTotal = 0
    public private(set) var lastReceivedAt: Date?
    /// Most recent received events, newest first.
    public private(set) var recentReceived: [ReceivedEventRecord] = []
    /// The comparison of both logs for the session in progress, refreshed twice a second.
    public private(set) var liveReport: DiagnosticsReport?
    public private(set) var sessions: [DiagnosticSessionSummary] = []
    public var selectedSessionID: UUID? {
        didSet { if oldValue != selectedSessionID { loadSelectedReport() } }
    }
    public private(set) var selectedReport: DiagnosticsReport?
    public private(set) var recoveredSessionCount = 0
    public var errorMessage: String?

    public init(database: SQLiteDatabase, probe: any DiagnosticTargetProbe, sink: any DiagnosticEventSink,
                clock: any AutomationClock = SystemClock(), inactiveGracePeriod: TimeInterval = 5) {
        self.probe = probe
        repository = DiagnosticsRepository(database: database)
        engine = DiagnosticsEngine(probe: probe, sink: sink, clock: clock, recorder: repository,
                                   inactiveGracePeriod: inactiveGracePeriod)
    }

    // MARK: - Lifecycle

    public func bootstrap() {
        guard !isBootstrapped else { return }
        plan = repository.loadPlan()
        isBootstrapped = true
        do {
            recoveredSessionCount = try repository.recoverUnfinished()
        } catch {
            errorMessage = "Could not prepare diagnostics history: \(error.localizedDescription)"
        }
        reloadSessions()
        selectedSessionID = sessions.first?.id
        startObservingEngine()
    }

    /// Stops generation and records the session in progress as interrupted, synchronously.
    public func shutdown() {
        flushReceived()
        if let id = engine.activeSessionID ?? snapshot.sessionID, snapshot.isActive {
            engine.terminate(sessionID: id)
        } else {
            engine.killSwitch.trip()
        }
        engine.emergencyStop()
        updatesTask?.cancel()
        refreshTask?.cancel()
    }

    private func startObservingEngine() {
        guard updatesTask == nil else { return }
        let updates = engine.updates
        updatesTask = Task { [weak self] in
            for await snapshot in updates {
                guard let self else { return }
                self.apply(snapshot)
            }
        }
    }

    func apply(_ newSnapshot: DiagnosticsSnapshot) {
        let previous = snapshot
        snapshot = newSnapshot
        if newSnapshot.phase == .generating, previous.sessionID != newSnapshot.sessionID {
            startRefreshing()
        }
        if newSnapshot.phase == .idle, previous.isActive {
            sessionEnded(id: previous.sessionID ?? newSnapshot.sessionID)
        }
    }

    // MARK: - Derived state

    public var isActive: Bool { snapshot.isActive }

    public var isPermissionGranted: Bool { probe.isInputPermissionGranted() }

    /// Why a session cannot start right now, or nil.
    public var startBlocker: String? {
        if isActive { return "A diagnostics session is already running." }
        if let external = externalBlocker?() { return external }
        if !probe.isInputPermissionGranted() { return "Grant Accessibility permission in Settings." }
        if let issue = plan.validationIssues.first { return issue }
        if probe.targetState() == .closed { return "Open the Test Window first." }
        return nil
    }

    public var selectedSession: DiagnosticSessionSummary? {
        sessions.first { $0.id == selectedSessionID }
    }

    // MARK: - Control

    public func start() async {
        if let blocker = startBlocker {
            errorMessage = blocker
            return
        }
        receivedCounts = [:]
        receivedTotal = 0
        lastReceivedAt = nil
        recentReceived = []
        liveReport = DiagnosticsReport()
        do {
            let id = try await engine.start(plan: plan)
            // Reflect the new session at once rather than waiting for the update stream to catch up.
            let current = await engine.currentSnapshot
            if snapshot.sessionID != id, current.sessionID == id, current.isActive { apply(current) }
        } catch {
            liveReport = nil
            errorMessage = error.localizedDescription
        }
    }

    public func stop() {
        Task { await engine.stop() }
    }

    /// Stops generating immediately.
    public func emergencyStop() {
        engine.emergencyStop()
    }

    /// Called by the Test Window for every event it observes. Events are persisted only while a
    /// session is collecting; outside a session they are shown but not stored.
    public func receive(_ event: CapturedEvent) {
        let sessionID = engine.activeSessionID
        let sequence = event.sequence
        let record = ReceivedEventRecord(id: nextLocalID, sessionID: sessionID ?? UUID(), kind: event.kind,
                                         timestamp: event.timestamp, sequence: sequence,
                                         source: sequence == nil ? .untagged : .taggedSynthetic,
                                         detail: event.detail)
        nextLocalID += 1
        receivedCounts[event.kind, default: 0] += 1
        receivedTotal += 1
        lastReceivedAt = event.timestamp
        recentReceived.insert(record, at: 0)
        if recentReceived.count > Self.recentLimit { recentReceived.removeLast(recentReceived.count - Self.recentLimit) }
        if sessionID != nil { pendingReceived.append(record) }
    }

    /// Clears the idle counters shown in the Test Window.
    public func resetCounters() {
        guard !isActive else { return }
        receivedCounts = [:]
        receivedTotal = 0
        lastReceivedAt = nil
        recentReceived = []
    }

    /// Writes buffered received events to SQLite.
    public func flushReceived() {
        guard !pendingReceived.isEmpty else { return }
        let batch = pendingReceived
        pendingReceived = []
        do {
            try repository.recordReceived(batch)
        } catch {
            errorMessage = "Could not save received events: \(error.localizedDescription)"
        }
    }

    /// Recomputes the live report from SQLite. Internal so tests can call it directly.
    func refreshLiveReport() {
        flushReceived()
        guard let id = snapshot.sessionID, snapshot.isActive else { return }
        liveReport = try? repository.report(sessionID: id, now: Date())
    }

    private func startRefreshing() {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(Self.refreshInterval * 1_000_000_000))
                guard let self, self.snapshot.isActive else { return }
                self.refreshLiveReport()
            }
        }
    }

    private func sessionEnded(id: UUID?) {
        refreshTask?.cancel()
        flushReceived()
        reloadSessions()
        if let id {
            liveReport = try? repository.report(sessionID: id)
            if selectedSessionID == id { loadSelectedReport() } else { selectedSessionID = id }
        }
    }

    // MARK: - History

    public func reloadSessions() {
        do {
            sessions = try repository.sessions()
        } catch {
            errorMessage = "Could not load diagnostics history: \(error.localizedDescription)"
        }
    }

    private func loadSelectedReport() {
        selectedReport = selectedSessionID.flatMap { try? repository.report(sessionID: $0) }
    }

    public func deleteSession(id: UUID) {
        guard id != snapshot.sessionID || !isActive else {
            errorMessage = "This session is still running."
            return
        }
        do {
            try repository.deleteSession(id: id)
            reloadSessions()
            if selectedSessionID == id { selectedSessionID = sessions.first?.id }
        } catch {
            errorMessage = "Could not delete the session: \(error.localizedDescription)"
        }
    }

    public func clearHistory() {
        do {
            try repository.clearFinished()
            reloadSessions()
            selectedSessionID = sessions.first?.id
        } catch {
            errorMessage = "Could not clear diagnostics history: \(error.localizedDescription)"
        }
    }
}
