import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif
@testable import MotionLabCore

/// A scriptable stand-in for the macOS environment.
final class FakeEnvironment: TargetEnvironment, @unchecked Sendable {
    private let lock = NSLock()
    private var _status: TargetStatus
    private var _focus: FocusAssessment = .textInput(role: "AXTextArea")
    private var _permission = true
    private var _cursor = CGPoint(x: 10, y: 10)
    private var _activateMakesFrontmost = true
    private(set) var activationCount = 0
    let window: CGRect
    var candidates: [TargetApplication] = []

    init(window: CGRect = CGRect(x: 100, y: 100, width: 800, height: 600), status: TargetStatus? = nil) {
        self.window = window
        _status = status ?? .frontmost(window: window)
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock(); defer { lock.unlock() }
        return body()
    }

    func setStatus(_ status: TargetStatus) { locked { _status = status } }
    func setFrontmost() { locked { _status = .frontmost(window: window) } }
    func setFocus(_ focus: FocusAssessment) { locked { _focus = focus } }
    func setPermission(_ granted: Bool) { locked { _permission = granted } }
    func setActivateMakesFrontmost(_ value: Bool) { locked { _activateMakesFrontmost = value } }
    func setCursor(_ point: CGPoint) { locked { _cursor = point } }

    func isInputPermissionGranted() -> Bool { locked { _permission } }
    func status(of target: TargetApplication) -> TargetStatus { locked { _status } }
    func focus(in target: TargetApplication) -> FocusAssessment { locked { _focus } }
    func cursorPosition() -> CGPoint? { locked { _cursor } }

    func activate(_ target: TargetApplication) async -> Bool {
        locked {
            activationCount += 1
            if _activateMakesFrontmost, _status != .terminated { _status = .frontmost(window: window) }
        }
        return true
    }

    func candidateTargets() async -> [TargetApplication] { candidates }
}

/// Records every event instead of posting it.
final class RecordingSink: EventSink, @unchecked Sendable {
    private let lock = NSLock()
    private var _moves: [CGPoint] = []
    private var _keys: [(Keystroke, Int32)] = []
    private weak var environment: FakeEnvironment?

    init(environment: FakeEnvironment? = nil) {
        self.environment = environment
    }

    var moves: [CGPoint] { lock.lock(); defer { lock.unlock() }; return _moves }
    var keystrokes: [Keystroke] { lock.lock(); defer { lock.unlock() }; return _keys.map(\.0) }
    var keystrokePIDs: [Int32] { lock.lock(); defer { lock.unlock() }; return _keys.map(\.1) }
    var total: Int { lock.lock(); defer { lock.unlock() }; return _moves.count + _keys.count }

    func moveMouse(to point: CGPoint) throws {
        lock.lock(); _moves.append(point); lock.unlock()
        environment?.setCursor(point)
    }

    func type(_ keystroke: Keystroke, targetPID: Int32) throws {
        lock.lock(); _keys.append((keystroke, targetPID)); lock.unlock()
    }
}

let testTarget = TargetApplication(processIdentifier: 4242, bundleIdentifier: "com.example.TestApp", name: "TestApp")

func makeProfile(
    duration: Double = 5,
    sessions: Int = 1,
    pause: Double = 0,
    mouse: Bool = true,
    keyboard: Bool = false,
    movementDuration: Double = 0.1,
    mouseInterval: Double = 0.2,
    keyInterval: Double = 0.05,
    text: String = "abc"
) -> AutomationProfile {
    // The engine clamps sessions to at least 5 s, so engine tests pair this with `FastClock`.
    AutomationProfile(
        name: "Test",
        mouse: MouseSettings(isEnabled: mouse, pattern: .curved, movementDuration: movementDuration,
                             interval: mouseInterval, edgeInset: 20),
        keyboard: KeyboardSettings(isEnabled: keyboard, testText: text, interval: keyInterval,
                                   allowReturnAndTab: false, requireTextInputFocus: true),
        schedule: ScheduleSettings(sessionDuration: duration, pauseBetweenSessions: pause, sessionCount: sessions)
    )
}

/// A clock that runs `factor` times faster than real time, so 5 s sessions finish quickly.
struct FastClock: AutomationClock {
    let factor: Double
    private let origin = ProcessInfo.processInfo.systemUptime

    init(factor: Double = 20) {
        self.factor = factor
    }

    func now() -> TimeInterval {
        (ProcessInfo.processInfo.systemUptime - origin) * factor
    }

    func sleep(seconds: TimeInterval) async throws {
        try await Task.sleep(nanoseconds: UInt64(max(0, seconds / factor) * 1_000_000_000))
    }
}

/// Polls `condition` until it is true or the timeout elapses.
func eventually(timeout: TimeInterval = 5, _ condition: @Sendable () async -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if await condition() { return true }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
    return await condition()
}
