import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// A single synthetic keystroke.
public enum Keystroke: Hashable, Sendable {
    /// One user-perceived character, delivered as a Unicode string on a key-down/key-up pair.
    case text(String)
    case returnKey
    case tab
}

/// Where synthetic events are delivered. The macOS implementation posts Core Graphics events
/// tagged with `SyntheticEventMarker.userData`; tests use a recording fake.
public protocol EventSink: Sendable {
    /// Moves the pointer to `point` in global display coordinates (origin at the top-left of the main display).
    func moveMouse(to point: CGPoint) throws
    /// Delivers one keystroke to the process `targetPID` only.
    func type(_ keystroke: Keystroke, targetPID: Int32) throws
}

/// The state of the authorised target as seen by the safety guard.
public enum TargetStatus: Equatable, Sendable {
    /// The target is the active application. `window` is the frame of its front window, if it has one.
    case frontmost(window: CGRect?)
    /// The target is running but another application is active.
    case inactive
    /// The target process no longer exists.
    case terminated
}

/// What currently holds keyboard focus, as reported by the Accessibility API.
public enum FocusAssessment: Equatable, Sendable {
    /// A text field, text area, combo box or search field of the target.
    case textInput(role: String)
    /// A focused element that does not accept text (button, list, ...).
    case nonTextElement(role: String)
    /// A password field. Keystrokes are never delivered.
    case secureField
    /// macOS Secure Event Input is on (some app is collecting a password). Keystrokes are never delivered.
    case secureInputActive
    /// Keyboard focus belongs to another process.
    case otherApplication
    /// The target has no focused element.
    case noFocusedElement
    /// Focus could not be determined (for example, Accessibility permission was revoked).
    case unavailable(String)
}

/// Everything the engine needs to know about the outside world.
public protocol TargetEnvironment: Sendable {
    /// Whether the process may post synthetic events (Accessibility permission on macOS).
    func isInputPermissionGranted() -> Bool
    func status(of target: TargetApplication) -> TargetStatus
    func focus(in target: TargetApplication) -> FocusAssessment
    func cursorPosition() -> CGPoint?
    /// Asks the target to become the active application. Returns false if it could not be asked.
    func activate(_ target: TargetApplication) async -> Bool
    /// Running applications the user may choose as a target (MotionLab itself excluded).
    func candidateTargets() async -> [TargetApplication]
}

/// Monotonic time and sleeping, injectable for tests.
public protocol AutomationClock: Sendable {
    /// Monotonic seconds.
    func now() -> TimeInterval
    func sleep(seconds: TimeInterval) async throws
}

public struct SystemClock: AutomationClock {
    public init() {}

    public func now() -> TimeInterval {
        ProcessInfo.processInfo.systemUptime
    }

    public func sleep(seconds: TimeInterval) async throws {
        guard seconds > 0 else {
            await Task.yield()
            try Task.checkCancellation()
            return
        }
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }
}

/// Value written into every synthetic event so that any observer can tell it apart from real input.
/// MotionLab never tries to make its events look like a person's.
public enum SyntheticEventMarker {
    /// ASCII "MOTNLAB" packed into an Int64.
    public static let userData: Int64 = 0x4D4F_544E_4C41_42
}
