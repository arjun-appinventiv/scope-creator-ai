import Foundation
import Observation

/// Services the app model needs. The macOS app passes real implementations; tests pass fakes.
public struct AppDependencies: Sendable {
    public var database: SQLiteDatabase
    public var environment: any TargetEnvironment
    public var sink: any EventSink
    public var clock: any AutomationClock
    /// The Diagnostics Lab's Test Window and event poster. Nil where there is no Test Window.
    public var diagnosticProbe: (any DiagnosticTargetProbe)?
    public var diagnosticSink: (any DiagnosticEventSink)?

    public init(database: SQLiteDatabase, environment: any TargetEnvironment, sink: any EventSink,
                clock: any AutomationClock = SystemClock(),
                diagnosticProbe: (any DiagnosticTargetProbe)? = nil,
                diagnosticSink: (any DiagnosticEventSink)? = nil) {
        self.database = database
        self.environment = environment
        self.sink = sink
        self.clock = clock
        self.diagnosticProbe = diagnosticProbe
        self.diagnosticSink = diagnosticSink
    }
}

/// A line in the live activity feed on the Automation screen.
public struct LiveLogLine: Identifiable, Hashable, Sendable {
    public let id: Int
    public let date: Date
    public let level: LogLevel
    public let message: String
}

/// Numbers shown on the dashboard.
public struct DashboardMetrics: Equatable, Sendable {
    public var status: String
    public var detail: String
    public var currentSessionStartedAt: Date?
    public var currentSessionActiveTime: TimeInterval
    public var totalMouseEvents: Int
    public var totalKeyboardEvents: Int
    public var completedSessions: Int
    public var totalSessions: Int
    public var profileName: String?

    /// Lifetime totals come from finished sessions in SQLite; the session in progress is added live.
    public static func make(summary: HistorySummary, snapshot: EngineSnapshot,
                            selectedProfileName: String?) -> DashboardMetrics {
        let inSession = snapshot.sessionStartedAt != nil
        return DashboardMetrics(
            status: snapshot.phase.statusLabel,
            detail: snapshot.phase.detailLabel,
            currentSessionStartedAt: snapshot.sessionStartedAt,
            currentSessionActiveTime: inSession ? snapshot.activeElapsed : 0,
            totalMouseEvents: summary.totalMouseEvents + (inSession ? snapshot.counters.mouseEvents : 0),
            totalKeyboardEvents: summary.totalKeyboardEvents + (inSession ? snapshot.counters.keyboardEvents : 0),
            completedSessions: summary.completedSessions,
            totalSessions: summary.totalSessions,
            profileName: snapshot.phase.isActive ? snapshot.profileName : selectedProfileName
        )
    }
}

/// The root view model. Owns persistence, the automation engine and all UI state.
@MainActor
@Observable
public final class AppModel {
    public static let liveLogLimit = 200

    // Services
    @ObservationIgnored public let engine: AutomationEngine
    @ObservationIgnored public let profileRepository: ProfileRepository
    @ObservationIgnored public let historyRepository: HistoryRepository
    @ObservationIgnored public let settingsRepository: SettingsRepository
    /// The Diagnostics Lab. Shares the database and the emergency stop with automation.
    @ObservationIgnored public let diagnostics: DiagnosticsModel
    @ObservationIgnored private let environment: any TargetEnvironment
    @ObservationIgnored private var updatesTask: Task<Void, Never>?
    @ObservationIgnored private var lastSessionID: UUID?
    @ObservationIgnored private var lastPhase: EnginePhase = .idle
    @ObservationIgnored private var lastMessageSequence = 0

    // State
    public private(set) var profiles: [AutomationProfile] = []
    public var selectedProfileID: UUID? {
        didSet {
            guard oldValue != selectedProfileID else { return }
            updateSettings { $0.lastProfileID = selectedProfileID }
            adoptPreferredTarget()
        }
    }
    public var selectedTarget: TargetApplication?
    public private(set) var availableTargets: [TargetApplication] = []
    public private(set) var snapshot = EngineSnapshot.idle
    public private(set) var summary = HistorySummary()
    public private(set) var sessions: [SessionRecord] = []
    public private(set) var liveLog: [LiveLogLine] = []
    /// Application settings. Every change is persisted immediately.
    public var settings = AppSettings() {
        didSet {
            let clamped = min(max(settings.focusLossGracePeriod, AppSettings.gracePeriodRange.lowerBound),
                              AppSettings.gracePeriodRange.upperBound)
            if clamped != settings.focusLossGracePeriod { settings.focusLossGracePeriod = clamped }
            guard settings != oldValue, isBootstrapped else { return }
            do {
                try settingsRepository.save(settings)
            } catch {
                errorMessage = "Could not save settings: \(error.localizedDescription)"
            }
        }
    }
    @ObservationIgnored private var isBootstrapped = false
    public private(set) var recoveredSessionCount = 0
    public private(set) var isPermissionGranted = false
    /// A user-facing error to present in an alert. Set to nil to dismiss.
    public var errorMessage: String?

    public init(dependencies: AppDependencies) {
        environment = dependencies.environment
        profileRepository = ProfileRepository(database: dependencies.database)
        historyRepository = HistoryRepository(database: dependencies.database)
        settingsRepository = SettingsRepository(database: dependencies.database)
        engine = AutomationEngine(environment: dependencies.environment, sink: dependencies.sink,
                                  clock: dependencies.clock, recorder: historyRepository)
        diagnostics = DiagnosticsModel(database: dependencies.database,
                                       probe: dependencies.diagnosticProbe ?? UnavailableDiagnosticProbe(),
                                       sink: dependencies.diagnosticSink ?? UnavailableDiagnosticSink(),
                                       clock: dependencies.clock)
        diagnostics.externalBlocker = { [weak self] in
            guard let self else { return nil }
            if !self.settings.hasAcceptedUsagePolicy { return "Accept the authorised-use notice first." }
            if self.isAutomationActive { return "Stop automation before running diagnostics." }
            return nil
        }
    }

    // MARK: - Lifecycle

    /// Loads persisted state, repairs sessions left open by a crash and starts observing the engine.
    public func bootstrap() {
        settings = settingsRepository.load()
        isBootstrapped = true
        do {
            recoveredSessionCount = try historyRepository.recoverUnfinishedSessions()
            try profileRepository.seedDefaultsIfEmpty()
        } catch {
            errorMessage = "Could not prepare the database: \(error.localizedDescription)"
        }
        reloadProfiles()
        if let id = settings.lastProfileID, profiles.contains(where: { $0.id == id }) {
            selectedProfileID = id
        } else {
            selectedProfileID = profiles.first?.id
        }
        reloadHistory()
        refreshPermission()
        startObservingEngine()
        diagnostics.bootstrap()
    }

    /// Called when the app is about to quit. Stops every event immediately and records the
    /// session in progress as interrupted, synchronously, before the process exits.
    public func shutdown() {
        engine.killSwitch.trip()
        engine.emergencyStop()
        diagnostics.shutdown()
        if let id = snapshot.sessionID, snapshot.sessionStartedAt != nil {
            try? historyRepository.log(sessionID: id, level: .warning,
                                       message: "MotionLab quit while the session was running.", at: Date())
            try? historyRepository.sessionFinished(id: id, endedAt: Date(), duration: snapshot.activeElapsed,
                                                   counters: snapshot.counters, reason: .appTerminated,
                                                   errorMessage: nil)
        }
        updatesTask?.cancel()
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

    /// Applies an engine snapshot. Internal so tests can drive it directly.
    func apply(_ newSnapshot: EngineSnapshot) {
        let previousPhase = lastPhase
        snapshot = newSnapshot
        lastPhase = newSnapshot.phase

        if newSnapshot.messageSequence > lastMessageSequence, let message = newSnapshot.lastMessage {
            lastMessageSequence = newSnapshot.messageSequence
            liveLog.append(LiveLogLine(id: newSnapshot.messageSequence, date: Date(),
                                       level: newSnapshot.lastMessageLevel, message: message))
            if liveLog.count > Self.liveLogLimit {
                liveLog.removeFirst(liveLog.count - Self.liveLogLimit)
            }
        }

        // Refresh persisted totals whenever a session finishes or a new one starts.
        let sessionChanged = newSnapshot.sessionID != lastSessionID
        let sessionEnded = previousPhase != newSnapshot.phase
            && (newSnapshot.phase == .idle || newSnapshot.phase == .betweenSessions)
        if sessionChanged || sessionEnded {
            lastSessionID = newSnapshot.sessionID
            reloadHistory()
        }
    }

    // MARK: - Derived state

    public var selectedProfile: AutomationProfile? {
        profiles.first { $0.id == selectedProfileID }
    }

    public var metrics: DashboardMetrics {
        DashboardMetrics.make(summary: summary, snapshot: snapshot, selectedProfileName: selectedProfile?.name)
    }

    public var isAutomationActive: Bool { snapshot.phase.isActive }

    /// True while automation or a diagnostics session is generating events.
    public var isAnythingActive: Bool { isAutomationActive || diagnostics.isActive }

    /// Why the Start button is disabled, or nil if automation can start.
    public var startBlocker: String? {
        if isAutomationActive { return "Automation is already running." }
        if diagnostics.isActive { return "A diagnostics session is running." }
        if !settings.hasAcceptedUsagePolicy { return "Accept the authorised-use notice first." }
        if !isPermissionGranted { return "Grant Accessibility permission in Settings." }
        guard let profile = selectedProfile else { return "Choose a profile." }
        if let issue = profile.validationIssues.first { return issue }
        guard selectedTarget != nil else { return "Choose a test application." }
        return nil
    }

    // MARK: - Automation control

    public func startAutomation() async {
        if let blocker = startBlocker {
            errorMessage = blocker
            return
        }
        guard let profile = selectedProfile, let target = selectedTarget else { return }
        do {
            liveLog.removeAll()
            try await engine.start(profile: profile, target: target, policy: settings.safetyPolicy)
            // Reflect the run at once (the update stream may lag), so diagnostics cannot start alongside it.
            let current = await engine.currentSnapshot
            if current.phase.isActive, !snapshot.phase.isActive { apply(current) }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func pauseAutomation() {
        Task { await engine.pause() }
    }

    public func resumeAutomation() {
        Task { await engine.resume() }
    }

    public func stopAutomation() {
        Task { await engine.stop(reason: .userStopped) }
    }

    /// Stops every event, automation and diagnostics alike, synchronously; recording completes asynchronously.
    public func emergencyStop() {
        engine.emergencyStop()
        diagnostics.emergencyStop()
    }

    // MARK: - Targets and permission

    public func refreshTargets() async {
        availableTargets = await environment.candidateTargets()
        if let selected = selectedTarget,
           !availableTargets.contains(where: { $0.processIdentifier == selected.processIdentifier }) {
            selectedTarget = nil
        }
        adoptPreferredTarget()
    }

    public func refreshPermission() {
        isPermissionGranted = environment.isInputPermissionGranted()
    }

    private func adoptPreferredTarget() {
        guard selectedTarget == nil, !isAutomationActive,
              let match = TargetMatcher.match(selectedProfile?.preferredTarget, in: availableTargets) else { return }
        selectedTarget = match
    }

    // MARK: - Profiles

    public func reloadProfiles() {
        do {
            profiles = try profileRepository.all()
        } catch {
            errorMessage = "Could not load profiles: \(error.localizedDescription)"
        }
    }

    /// Validates and stores a profile. Returns the stored copy, or nil if it was rejected.
    @discardableResult
    public func saveProfile(_ profile: AutomationProfile) -> AutomationProfile? {
        let issues = profile.validationIssues
        guard issues.isEmpty else {
            errorMessage = issues.joined(separator: "\n")
            return nil
        }
        if profiles.contains(where: { $0.id != profile.id
            && $0.name.caseInsensitiveCompare(profile.name.trimmingCharacters(in: .whitespaces)) == .orderedSame }) {
            errorMessage = "A profile named \"\(profile.name)\" already exists."
            return nil
        }
        do {
            let stored = try profileRepository.save(profile)
            reloadProfiles()
            return stored
        } catch {
            errorMessage = "Could not save the profile: \(error.localizedDescription)"
            return nil
        }
    }

    @discardableResult
    public func createProfile() -> AutomationProfile? {
        let profile = AutomationProfile(name: uniqueName("New Profile"))
        let stored = saveProfile(profile)
        if let stored { selectedProfileID = stored.id }
        return stored
    }

    @discardableResult
    public func duplicateProfile(id: UUID) -> AutomationProfile? {
        guard var copy = profiles.first(where: { $0.id == id }) else { return nil }
        copy.id = UUID()
        copy.name = uniqueName(copy.name + " Copy")
        copy.createdAt = Date()
        return saveProfile(copy)
    }

    public func deleteProfile(id: UUID) {
        if isAutomationActive, snapshot.profileID == id {
            errorMessage = "This profile is in use. Stop automation before deleting it."
            return
        }
        do {
            try profileRepository.delete(id: id)
            reloadProfiles()
            if selectedProfileID == id { selectedProfileID = profiles.first?.id }
        } catch {
            errorMessage = "Could not delete the profile: \(error.localizedDescription)"
        }
    }

    /// Stores the currently selected target as the profile's preferred target.
    public func rememberSelectedTarget(forProfile id: UUID) {
        guard var profile = profiles.first(where: { $0.id == id }), let descriptor = selectedTarget?.descriptor else {
            return
        }
        profile.preferredTarget = descriptor
        saveProfile(profile)
    }

    private func uniqueName(_ base: String) -> String {
        let existing = Set(profiles.map { $0.name.lowercased() })
        if !existing.contains(base.lowercased()) { return base }
        var index = 2
        while existing.contains("\(base) \(index)".lowercased()) { index += 1 }
        return "\(base) \(index)"
    }

    // MARK: - History

    public func reloadHistory() {
        do {
            sessions = try historyRepository.sessions()
            summary = try historyRepository.summary()
        } catch {
            errorMessage = "Could not load activity history: \(error.localizedDescription)"
        }
    }

    public func logEntries(for sessionID: UUID) -> [SessionLogEntry] {
        (try? historyRepository.logEntries(sessionID: sessionID)) ?? []
    }

    public func deleteSession(id: UUID) {
        do {
            try historyRepository.deleteSession(id: id)
            reloadHistory()
        } catch {
            errorMessage = "Could not delete the session: \(error.localizedDescription)"
        }
    }

    public func clearHistory() {
        do {
            try historyRepository.clearFinished()
            reloadHistory()
        } catch {
            errorMessage = "Could not clear history: \(error.localizedDescription)"
        }
    }

    // MARK: - Settings

    public func updateSettings(_ change: (inout AppSettings) -> Void) {
        change(&settings)
    }

    public func acceptUsagePolicy() {
        updateSettings { $0.hasAcceptedUsagePolicy = true }
    }
}
