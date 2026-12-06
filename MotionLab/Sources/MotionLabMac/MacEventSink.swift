#if os(macOS)
import CoreGraphics
import Foundation
import MotionLabCore

public enum MacEventError: Error, LocalizedError {
    case eventCreationFailed

    public var errorDescription: String? {
        "macOS refused to create a synthetic event. Check Accessibility permission."
    }
}

/// Posts Core Graphics events.
///
/// - Every event carries `SyntheticEventMarker.userData` in `eventSourceUserData`, so other software
///   can always tell MotionLab's events from real input. MotionLab never disguises them.
/// - Pointer moves go to the HID tap (they move the visible cursor). The engine only produces them
///   while the target is frontmost and inside the target's window.
/// - Keystrokes are posted directly to the target process with `postToPid`, so they cannot reach
///   any other application even if focus changes between the safety check and delivery.
public final class MacEventSink: EventSink, @unchecked Sendable {
    // CGEventSource is thread-safe; it is never mutated after init.
    private let source: CGEventSource?

    public init() {
        source = CGEventSource(stateID: .privateState)
    }

    public func moveMouse(to point: CGPoint) throws {
        guard let event = CGEvent(mouseEventSource: source, mouseType: .mouseMoved,
                                  mouseCursorPosition: point, mouseButton: .left) else {
            throw MacEventError.eventCreationFailed
        }
        event.setIntegerValueField(.eventSourceUserData, value: SyntheticEventMarker.userData)
        event.post(tap: .cghidEventTap)
    }

    public func type(_ keystroke: Keystroke, targetPID: Int32) throws {
        let keyCode: CGKeyCode
        let text: String?
        switch keystroke {
        case .text(let string):
            keyCode = 0 // ignored by apps when a Unicode string is attached
            text = string
        case .returnKey:
            keyCode = 0x24 // kVK_Return
            text = nil
        case .tab:
            keyCode = 0x30 // kVK_Tab
            text = nil
        }

        for isDown in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: isDown) else {
                throw MacEventError.eventCreationFailed
            }
            if let text {
                let utf16 = Array(text.utf16)
                utf16.withUnsafeBufferPointer { buffer in
                    event.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: buffer.baseAddress)
                }
            }
            event.flags = [] // never send modifier shortcuts
            event.setIntegerValueField(.eventSourceUserData, value: SyntheticEventMarker.userData)
            event.postToPid(targetPID)
        }
    }
}
#endif
