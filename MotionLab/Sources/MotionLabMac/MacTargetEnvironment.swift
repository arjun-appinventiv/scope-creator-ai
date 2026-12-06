#if os(macOS)
import AppKit
import ApplicationServices
import Carbon.HIToolbox
import MotionLabCore

/// Live macOS implementation of `TargetEnvironment`.
///
/// Status and focus queries use the Accessibility and Core Graphics C APIs, which are safe to call
/// from the engine's background actor. AppKit calls (listing and activating apps) hop to the main actor.
public final class MacTargetEnvironment: TargetEnvironment {
    public init() {}

    // MARK: Permission

    public func isInputPermissionGranted() -> Bool {
        AXIsProcessTrusted()
    }

    // MARK: Target status

    public func status(of target: TargetApplication) -> TargetStatus {
        let pid = target.processIdentifier
        guard Self.processExists(pid) else { return .terminated }
        guard Self.frontmostProcessIdentifier() == pid else { return .inactive }
        return .frontmost(window: Self.focusedWindowFrame(pid: pid) ?? Self.frontWindowFrameFromWindowList(pid: pid))
    }

    public func cursorPosition() -> CGPoint? {
        CGEvent(source: nil)?.location
    }

    // MARK: Keyboard focus

    public func focus(in target: TargetApplication) -> FocusAssessment {
        guard AXIsProcessTrusted() else { return .unavailable("Accessibility permission is not granted") }
        // While any app holds Secure Event Input (password entry), never type.
        if IsSecureEventInputEnabled() { return .secureInputActive }

        let systemWide = AX.systemWide()
        guard let element = AX.element(systemWide, "AXFocusedUIElement") else { return .noFocusedElement }
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success else { return .unavailable("focused element has no process") }
        guard pid == target.processIdentifier else { return .otherApplication }

        let role = AX.string(element, "AXRole") ?? "AXUnknown"
        let subrole = AX.string(element, "AXSubrole")
        if role == "AXSecureTextField" || subrole == "AXSecureTextField" { return .secureField }
        let textRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]
        return textRoles.contains(role) ? .textInput(role: role) : .nonTextElement(role: role)
    }

    // MARK: AppKit (main actor)

    public func activate(_ target: TargetApplication) async -> Bool {
        let pid = target.processIdentifier
        return await MainActor.run {
            guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else { return false }
            return app.activate(options: [.activateAllWindows])
        }
    }

    public func candidateTargets() async -> [TargetApplication] {
        await MainActor.run {
            let ownPID = ProcessInfo.processInfo.processIdentifier
            return NSWorkspace.shared.runningApplications
                .filter { $0.activationPolicy == .regular && $0.processIdentifier != ownPID && !$0.isTerminated }
                .map { TargetApplication(processIdentifier: $0.processIdentifier,
                                         bundleIdentifier: $0.bundleIdentifier,
                                         name: $0.localizedName ?? $0.bundleIdentifier ?? "PID \($0.processIdentifier)") }
                .filter { !TargetSafetyList.isBlocked($0) }
                .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }
    }

    // MARK: Helpers

    static func processExists(_ pid: pid_t) -> Bool {
        guard pid > 0 else { return false }
        return kill(pid, 0) == 0 || errno == EPERM
    }

    /// The process owning keyboard focus system-wide.
    static func frontmostProcessIdentifier() -> pid_t? {
        let systemWide = AX.systemWide()
        if let app = AX.element(systemWide, "AXFocusedApplication") {
            var pid: pid_t = 0
            if AXUIElementGetPid(app, &pid) == .success { return pid }
        }
        // Fallback: the owner of the front-most normal window.
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], CGWindowID(0))
            as? [[String: Any]] else { return nil }
        for window in windows where (window["kCGWindowLayer"] as? Int) == 0 {
            if let owner = window["kCGWindowOwnerPID"] as? Int { return pid_t(owner) }
        }
        return nil
    }

    /// Frame of the target's focused window via Accessibility, in global top-left coordinates.
    static func focusedWindowFrame(pid: pid_t) -> CGRect? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, AX.timeout)
        guard let window = AX.element(app, "AXFocusedWindow") ?? AX.element(app, "AXMainWindow"),
              let origin = AX.point(window, "AXPosition"),
              let size = AX.size(window, "AXSize"),
              size.width > 0, size.height > 0 else { return nil }
        return CGRect(origin: origin, size: size)
    }

    /// Fallback using the window server list (front-to-back order).
    static func frontWindowFrameFromWindowList(pid: pid_t) -> CGRect? {
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], CGWindowID(0))
            as? [[String: Any]] else { return nil }
        for window in windows {
            guard (window["kCGWindowOwnerPID"] as? Int).map(pid_t.init) == pid,
                  (window["kCGWindowLayer"] as? Int) == 0,
                  ((window["kCGWindowAlpha"] as? Double) ?? 1) > 0,
                  let bounds = window["kCGWindowBounds"] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                  rect.width >= 50, rect.height >= 50 else { continue }
            return rect
        }
        return nil
    }
}

/// Small typed wrappers over AXUIElementCopyAttributeValue.
enum AX {
    /// Seconds before an Accessibility query to an unresponsive app gives up.
    static let timeout: Float = 1.0

    static func systemWide() -> AXUIElement {
        let element = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(element, timeout)
        return element
    }

    static func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value
    }

    static func element(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let value = value(element, attribute), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(value, to: AXUIElement.self)
    }

    static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        value(element, attribute) as? String
    }

    static func point(_ element: AXUIElement, _ attribute: String) -> CGPoint? {
        guard let value = value(element, attribute), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        return AXValueGetValue(unsafeDowncast(value, to: AXValue.self), .cgPoint, &point) ? point : nil
    }

    static func size(_ element: AXUIElement, _ attribute: String) -> CGSize? {
        guard let value = value(element, attribute), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var size = CGSize.zero
        return AXValueGetValue(unsafeDowncast(value, to: AXValue.self), .cgSize, &size) ? size : nil
    }
}
#endif
