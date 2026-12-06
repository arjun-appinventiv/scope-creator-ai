import Foundation

/// Application preferences, stored in the SQLite `settings` table as JSON.
public struct AppSettings: Codable, Hashable, Sendable {
    public static let gracePeriodRange: ClosedRange<Double> = 0...60

    /// The user has read and accepted the authorised-use notice. Automation cannot start until they do.
    public var hasAcceptedUsagePolicy: Bool
    /// See `SafetyPolicy.focusLossGracePeriod`.
    public var focusLossGracePeriod: Double
    /// Control-Option-Command-Period stops everything, even when MotionLab is in the background.
    public var emergencyHotkeyEnabled: Bool
    /// Any real (non-synthetic) mouse or keyboard input from the user stops automation.
    public var stopOnPhysicalInput: Bool
    /// Show the floating, non-activating control panel while automation runs.
    public var showFloatingControls: Bool
    /// The user explicitly asked for MotionLab to open at login. Never set automatically.
    /// Opening at login only opens the window: automation is never started automatically.
    public var launchAtLogin: Bool
    public var lastProfileID: UUID?

    public init(
        hasAcceptedUsagePolicy: Bool = false,
        focusLossGracePeriod: Double = 10,
        emergencyHotkeyEnabled: Bool = true,
        stopOnPhysicalInput: Bool = false,
        showFloatingControls: Bool = true,
        launchAtLogin: Bool = false,
        lastProfileID: UUID? = nil
    ) {
        self.hasAcceptedUsagePolicy = hasAcceptedUsagePolicy
        self.focusLossGracePeriod = focusLossGracePeriod
        self.emergencyHotkeyEnabled = emergencyHotkeyEnabled
        self.stopOnPhysicalInput = stopOnPhysicalInput
        self.showFloatingControls = showFloatingControls
        self.launchAtLogin = launchAtLogin
        self.lastProfileID = lastProfileID
    }

    public var safetyPolicy: SafetyPolicy {
        SafetyPolicy(focusLossGracePeriod: min(max(focusLossGracePeriod, Self.gracePeriodRange.lowerBound),
                                               Self.gracePeriodRange.upperBound))
    }
}
