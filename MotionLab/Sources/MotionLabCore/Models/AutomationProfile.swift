import Foundation

/// How the pointer travels between two points.
public enum MovementPattern: String, Codable, CaseIterable, Identifiable, Sendable {
    case straight
    case curved

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .straight: "Straight line"
        case .curved: "Curved (Bézier)"
        }
    }
}

/// Pointer movement settings.
public struct MouseSettings: Codable, Hashable, Sendable {
    public static let movementDurationRange: ClosedRange<Double> = 0.1...10
    public static let intervalRange: ClosedRange<Double> = 0.2...600
    public static let edgeInsetRange: ClosedRange<Double> = 0...300

    public var isEnabled: Bool
    public var pattern: MovementPattern
    /// Seconds a single movement takes from start to end point.
    public var movementDuration: Double
    /// Seconds of rest between the end of one movement and the start of the next (execution frequency).
    public var interval: Double
    /// Distance in points the pointer keeps from the edges of the target window.
    public var edgeInset: Double

    public init(
        isEnabled: Bool = true,
        pattern: MovementPattern = .curved,
        movementDuration: Double = 0.8,
        interval: Double = 2.0,
        edgeInset: Double = 40
    ) {
        self.isEnabled = isEnabled
        self.pattern = pattern
        self.movementDuration = movementDuration
        self.interval = interval
        self.edgeInset = edgeInset
    }

    /// Approximate number of movements per minute, for display.
    public var movementsPerMinute: Double {
        60 / (movementDuration + interval)
    }
}

/// Keyboard test settings.
public struct KeyboardSettings: Codable, Hashable, Sendable {
    public static let intervalRange: ClosedRange<Double> = 0.05...60
    public static let maxTextLength = 2_000

    public var isEnabled: Bool
    /// The characters typed, in order, looping when the end is reached.
    public var testText: String
    /// Seconds between keystrokes.
    public var interval: Double
    /// When false, newlines and tabs in `testText` are skipped so the test never submits forms.
    public var allowReturnAndTab: Bool
    /// When true, keystrokes are only delivered while a text input (field, area, combo box,
    /// search field) has keyboard focus inside the target application.
    public var requireTextInputFocus: Bool

    public init(
        isEnabled: Bool = false,
        testText: String = "MotionLab keyboard test. ",
        interval: Double = 0.4,
        allowReturnAndTab: Bool = false,
        requireTextInputFocus: Bool = true
    ) {
        self.isEnabled = isEnabled
        self.testText = testText
        self.interval = interval
        self.allowReturnAndTab = allowReturnAndTab
        self.requireTextInputFocus = requireTextInputFocus
    }
}

/// Session scheduling settings.
public struct ScheduleSettings: Codable, Hashable, Sendable {
    public static let sessionDurationRange: ClosedRange<Double> = 5...(8 * 3600)
    public static let pauseRange: ClosedRange<Double> = 0...(4 * 3600)
    public static let sessionCountRange: ClosedRange<Int> = 1...100

    /// Active seconds per session (time spent paused does not count).
    public var sessionDuration: Double
    /// Seconds to wait between consecutive sessions.
    public var pauseBetweenSessions: Double
    /// Number of sessions to run back to back. Always finite: MotionLab never runs unbounded.
    public var sessionCount: Int

    public init(sessionDuration: Double = 60, pauseBetweenSessions: Double = 10, sessionCount: Int = 1) {
        self.sessionDuration = sessionDuration
        self.pauseBetweenSessions = pauseBetweenSessions
        self.sessionCount = sessionCount
    }

    /// Upper bound on wall time for the whole run, excluding manual pauses.
    public var plannedTotalDuration: Double {
        Double(sessionCount) * sessionDuration + Double(max(0, sessionCount - 1)) * pauseBetweenSessions
    }
}

/// A remembered target application, matched by bundle identifier when the profile is loaded.
public struct TargetDescriptor: Codable, Hashable, Sendable {
    public var bundleIdentifier: String
    public var name: String

    public init(bundleIdentifier: String, name: String) {
        self.bundleIdentifier = bundleIdentifier
        self.name = name
    }
}

/// A named, reusable automation configuration.
public struct AutomationProfile: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var notes: String
    public var mouse: MouseSettings
    public var keyboard: KeyboardSettings
    public var schedule: ScheduleSettings
    public var preferredTarget: TargetDescriptor?
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        notes: String = "",
        mouse: MouseSettings = MouseSettings(),
        keyboard: KeyboardSettings = KeyboardSettings(),
        schedule: ScheduleSettings = ScheduleSettings(),
        preferredTarget: TargetDescriptor? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.notes = notes
        self.mouse = mouse
        self.keyboard = keyboard
        self.schedule = schedule
        self.preferredTarget = preferredTarget
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    /// Problems that prevent the profile from being saved or run.
    public var validationIssues: [String] {
        var issues: [String] = []
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            issues.append("Profile name must not be empty.")
        }
        if !mouse.isEnabled && !keyboard.isEnabled {
            issues.append("Enable mouse movement, keyboard input, or both.")
        }
        if keyboard.isEnabled {
            let planner = KeystrokePlanner(text: keyboard.testText, allowReturnAndTab: keyboard.allowReturnAndTab)
            if planner.isEmpty {
                issues.append("Keyboard test text has no typeable characters.")
            }
            if keyboard.testText.count > KeyboardSettings.maxTextLength {
                issues.append("Keyboard test text is longer than \(KeyboardSettings.maxTextLength) characters.")
            }
        }
        return issues
    }

    public var isValid: Bool { validationIssues.isEmpty }

    /// Returns a copy with every numeric setting clamped into its supported range.
    public func clamped() -> AutomationProfile {
        var copy = self
        copy.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.mouse.movementDuration = clampValue(mouse.movementDuration, MouseSettings.movementDurationRange)
        copy.mouse.interval = clampValue(mouse.interval, MouseSettings.intervalRange)
        copy.mouse.edgeInset = clampValue(mouse.edgeInset, MouseSettings.edgeInsetRange)
        copy.keyboard.interval = clampValue(keyboard.interval, KeyboardSettings.intervalRange)
        copy.keyboard.testText = String(keyboard.testText.prefix(KeyboardSettings.maxTextLength))
        copy.schedule.sessionDuration = clampValue(schedule.sessionDuration, ScheduleSettings.sessionDurationRange)
        copy.schedule.pauseBetweenSessions = clampValue(schedule.pauseBetweenSessions, ScheduleSettings.pauseRange)
        copy.schedule.sessionCount = min(max(schedule.sessionCount, ScheduleSettings.sessionCountRange.lowerBound),
                                         ScheduleSettings.sessionCountRange.upperBound)
        return copy
    }
}

private func clampValue(_ value: Double, _ range: ClosedRange<Double>) -> Double {
    guard value.isFinite else { return range.lowerBound }
    return min(max(value, range.lowerBound), range.upperBound)
}

public extension AutomationProfile {
    /// Profiles created on first launch.
    static func defaultProfiles(now: Date = Date()) -> [AutomationProfile] {
        [
            AutomationProfile(
                name: "Gentle Curves",
                notes: "Slow curved pointer movement only. A safe first test.",
                mouse: MouseSettings(isEnabled: true, pattern: .curved, movementDuration: 1.2, interval: 2.5, edgeInset: 60),
                keyboard: KeyboardSettings(isEnabled: false),
                schedule: ScheduleSettings(sessionDuration: 60, pauseBetweenSessions: 10, sessionCount: 1),
                createdAt: now, updatedAt: now
            ),
            AutomationProfile(
                name: "Typing Smoke Test",
                notes: "Types a short phrase into the focused text field of the test app, plus straight pointer moves.",
                mouse: MouseSettings(isEnabled: true, pattern: .straight, movementDuration: 0.5, interval: 4, edgeInset: 80),
                keyboard: KeyboardSettings(isEnabled: true, testText: "The quick brown fox jumps over the lazy dog. ",
                                           interval: 0.25, allowReturnAndTab: false, requireTextInputFocus: true),
                schedule: ScheduleSettings(sessionDuration: 120, pauseBetweenSessions: 15, sessionCount: 3),
                createdAt: now, updatedAt: now
            ),
        ]
    }
}
