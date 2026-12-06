#if os(macOS)
import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import MotionLabCore

/// Tracks MotionLab's own Test Window. Updated on the main thread by the Test Window's capture
/// view; read from the diagnostics engine's actor.
public final class TestWindowProbe: DiagnosticTargetProbe, @unchecked Sendable {
    private let lock = NSLock()
    private var captureArea: CGRect?
    private var isActive = false
    private var _windowNumber: Int?

    public init() {}

    public var targetName: String { "MotionLab Test Window" }

    /// The CGWindowID of the Test Window while it is open.
    public var windowNumber: Int? {
        lock.lock(); defer { lock.unlock() }
        return _windowNumber
    }

    /// - Parameter captureArea: the capture view's frame in global display coordinates (top-left origin).
    public func update(captureArea: CGRect?, isActive: Bool, windowNumber: Int?) {
        lock.lock()
        self.captureArea = captureArea
        self.isActive = isActive
        _windowNumber = windowNumber
        lock.unlock()
    }

    public func markClosed() {
        update(captureArea: nil, isActive: false, windowNumber: nil)
    }

    public func isInputPermissionGranted() -> Bool { AXIsProcessTrusted() }

    public func targetState() -> DiagnosticTargetState {
        lock.lock(); defer { lock.unlock() }
        guard _windowNumber != nil, let captureArea, !captureArea.isEmpty else { return .closed }
        return isActive ? .ready(captureArea: captureArea) : .inactive
    }

    public func activateTestWindow() async -> Bool {
        guard let number = windowNumber else { return false }
        return await MainActor.run {
            guard let window = NSApp.window(withWindowNumber: number) else { return false }
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
            return true
        }
    }
}

/// Posts Diagnostics Lab events. Every event is addressed to MotionLab's own Test Window:
///
/// - Each carries `DiagnosticTag.encode(sequence)` in `eventSourceUserData`, so it is always
///   identifiable as synthetic and can be matched exactly when it is received.
/// - Pointer events (move, click, scroll) are posted only after confirming that the frontmost
///   window at the event position is the Test Window. Otherwise `DiagnosticsError.obstructed`
///   is thrown and nothing is posted, so a click can never land in another application.
/// - Keystrokes are posted to MotionLab's own process only (`postToPid(getpid())`).
public final class MacDiagnosticEventSink: DiagnosticEventSink, @unchecked Sendable {
    private let source: CGEventSource?
    private let probe: TestWindowProbe

    public init(probe: TestWindowProbe) {
        self.probe = probe
        source = CGEventSource(stateID: .privateState)
        // Warping the cursor must not mute the following events.
        source?.localEventsSuppressionInterval = 0
    }

    public func post(_ request: DiagnosticEventRequest) throws {
        let point = CGPoint(x: request.x, y: request.y)
        switch request.kind {
        case .mouseMove:
            try ensureTestWindow(at: point)
            let event = try make(CGEvent(mouseEventSource: source, mouseType: .mouseMoved,
                                         mouseCursorPosition: point, mouseButton: .left), request)
            event.post(tap: .cghidEventTap)

        case .mouseClick:
            try ensureTestWindow(at: point)
            CGWarpMouseCursorPosition(point)
            let down = try make(CGEvent(mouseEventSource: source, mouseType: .leftMouseDown,
                                        mouseCursorPosition: point, mouseButton: .left), request)
            let up = try make(CGEvent(mouseEventSource: source, mouseType: .leftMouseUp,
                                      mouseCursorPosition: point, mouseButton: .left), request)
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)

        case .scroll:
            try ensureTestWindow(at: point)
            CGWarpMouseCursorPosition(point)
            let event = try make(CGEvent(scrollWheelEvent2Source: source, units: .line, wheelCount: 1,
                                         wheel1: Int32(request.scrollDelta), wheel2: 0, wheel3: 0), request)
            event.location = point
            event.post(tap: .cghidEventTap)

        case .keyboard:
            let pid = getpid()
            for isDown in [true, false] {
                let event = try make(CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: isDown), request)
                let utf16 = Array(request.text.utf16)
                utf16.withUnsafeBufferPointer { buffer in
                    event.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: buffer.baseAddress)
                }
                event.postToPid(pid)
            }
        }
    }

    private func make(_ event: CGEvent?, _ request: DiagnosticEventRequest) throws -> CGEvent {
        guard let event else { throw MacEventError.eventCreationFailed }
        event.flags = [] // never a modifier shortcut
        event.setIntegerValueField(.eventSourceUserData, value: request.tag)
        return event
    }

    private func ensureTestWindow(at point: CGPoint) throws {
        guard let number = probe.windowNumber,
              Self.frontmostWindowNumber(at: point) == number else { throw DiagnosticsError.obstructed }
    }

    /// The window number of the frontmost visible window containing `point` (global, top-left origin).
    static func frontmostWindowNumber(at point: CGPoint) -> Int? {
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                       kCGNullWindowID) as? [[String: Any]] else { return nil }
        for info in windows { // front to back
            guard let boundsDictionary = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDictionary),
                  bounds.contains(point) else { continue }
            if let alpha = info[kCGWindowAlpha as String] as? Double, alpha <= 0.01 { continue }
            return info[kCGWindowNumber as String] as? Int
        }
        return nil
    }
}
#endif
