import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// A lock-protected flag checked synchronously before every single synthetic event.
///
/// Tripping it takes effect immediately, from any thread, without waiting for the engine
/// actor to be scheduled. This is what makes the emergency stop instantaneous.
public final class KillSwitch: @unchecked Sendable {
    private let lock = NSLock()
    private var tripped = false
    private var _generation: UInt64 = 0

    public init() {}

    /// Incremented on every `reset()`, i.e. once per run. Lets a delayed stop request
    /// recognise that it belongs to a run that has already ended.
    public var generation: UInt64 {
        lock.lock(); defer { lock.unlock() }
        return _generation
    }

    public var isTripped: Bool {
        lock.lock(); defer { lock.unlock() }
        return tripped
    }

    public func trip() {
        lock.lock(); tripped = true; lock.unlock()
    }

    public func reset() {
        lock.lock(); tripped = false; _generation &+= 1; lock.unlock()
    }
}

/// Wraps an `EventSink` so that nothing is posted once the kill switch has tripped.
public struct GuardedEventSink: EventSink {
    public let base: any EventSink
    public let killSwitch: KillSwitch

    public init(base: any EventSink, killSwitch: KillSwitch) {
        self.base = base
        self.killSwitch = killSwitch
    }

    public func moveMouse(to point: CGPoint) throws {
        guard !killSwitch.isTripped else { throw CancellationError() }
        try base.moveMouse(to: point)
    }

    public func type(_ keystroke: Keystroke, targetPID: Int32) throws {
        guard !killSwitch.isTripped else { throw CancellationError() }
        try base.type(keystroke, targetPID: targetPID)
    }
}
