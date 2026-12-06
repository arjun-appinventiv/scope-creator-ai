#if os(macOS)
import AppKit
import ApplicationServices
import MotionLabCore
import ServiceManagement

/// Accessibility permission, required to post events and to inspect keyboard focus.
public enum AccessibilityPermission {
    public static var isTrusted: Bool { AXIsProcessTrusted() }

    /// Shows the system prompt that lists MotionLab in Privacy & Security > Accessibility.
    @MainActor
    public static func request() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    /// Clears MotionLab's Accessibility entry and asks again.
    ///
    /// A locally built (ad-hoc signed) copy is identified by a hash of that exact build, so after a
    /// rebuild the old entry in System Settings can look enabled but no longer applies. Resetting the
    /// app's own entry and requesting again fixes that. Only MotionLab's own entry is touched.
    @MainActor
    public static func resetAndRequest() {
        let bundleID = Bundle.main.bundleIdentifier ?? "dev.motionlab.MotionLab"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        process.arguments = ["reset", "Accessibility", bundleID]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
        process.waitUntilExit()
        request()
        openSystemSettings()
    }

    @MainActor
    public static func openSystemSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// Opening MotionLab at login. Only ever changed when the user flips the switch in Settings.
/// Opening at login never starts automation: the user must still press Start.
public enum LaunchAtLogin {
    @MainActor
    public static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    @MainActor
    public static func setEnabled(_ enabled: Bool) throws {
        if enabled {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
    }
}

/// Control-Option-Command-Period: stops automation from anywhere, even while MotionLab is in the background.
@MainActor
public final class EmergencyHotkeyMonitor {
    public static let displayString = "⌃⌥⌘."
    private nonisolated static let periodKeyCode: UInt16 = 47 // kVK_ANSI_Period

    private var globalMonitor: Any?
    private var localMonitor: Any?
    private let action: @MainActor () -> Void

    public init(action: @escaping @MainActor () -> Void) {
        self.action = action
    }

    public var isRunning: Bool { globalMonitor != nil || localMonitor != nil }

    public func start() {
        guard !isRunning else { return }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard Self.isHotkey(event) else { return }
            MainActor.assumeIsolated { self?.action() }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard Self.isHotkey(event) else { return event }
            MainActor.assumeIsolated { self?.action() }
            return nil
        }
    }

    public func stop() {
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        globalMonitor = nil
        localMonitor = nil
    }

    nonisolated static func isHotkey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        return event.keyCode == periodKeyCode && flags == [.control, .option, .command]
    }
}

/// Optional: stop automation as soon as the user touches the mouse, trackpad or keyboard.
/// Events carrying MotionLab's synthetic marker are ignored.
@MainActor
public final class PhysicalInputMonitor {
    private var monitor: Any?
    private let action: @MainActor () -> Void

    public init(action: @escaping @MainActor () -> Void) {
        self.action = action
    }

    public var isRunning: Bool { monitor != nil }

    public func start() {
        guard monitor == nil else { return }
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown,
                                           .scrollWheel, .keyDown, .leftMouseDragged]
        monitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            let marker = event.cgEvent?.getIntegerValueField(.eventSourceUserData)
            guard marker != SyntheticEventMarker.userData else { return }
            MainActor.assumeIsolated { self?.action() }
        }
    }

    public func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}
#endif
