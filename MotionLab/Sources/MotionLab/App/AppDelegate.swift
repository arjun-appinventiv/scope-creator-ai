#if os(macOS)
import AppKit
import MotionLabCore
import MotionLabMac
import Observation
import SwiftUI

/// Owns the app model and the safety monitors, and guarantees that nothing keeps running
/// once MotionLab quits.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model: AppModel
    /// The Diagnostics Lab's Test Window, shared by the window's view and the event poster.
    let testWindowProbe: TestWindowProbe
    private let databaseError: String?
    private lazy var hotkeyMonitor = EmergencyHotkeyMonitor { [weak self] in self?.model.emergencyStop() }
    private lazy var physicalInputMonitor = PhysicalInputMonitor { [weak self] in
        guard let self, self.model.isAutomationActive else { return }
        self.model.emergencyStop()
    }
    private let controlPanel = FloatingControlPanelController()
    private var appliedLaunchAtLogin: Bool?

    override init() {
        var openError: String?
        let database: SQLiteDatabase
        do {
            database = try DatabaseLocation.open(at: DatabaseLocation.defaultURL())
        } catch {
            openError = "The activity database could not be opened (\(error.localizedDescription)). "
                + "History will not be saved this time."
            // Fall back to a private in-memory store so the app still works.
            database = (try? DatabaseLocation.openInMemory())!
        }
        databaseError = openError
        let probe = TestWindowProbe()
        testWindowProbe = probe
        model = AppModel(dependencies: AppDependencies(database: database,
                                                       environment: MacTargetEnvironment(),
                                                       sink: MacEventSink(),
                                                       diagnosticProbe: probe,
                                                       diagnosticSink: MacDiagnosticEventSink(probe: probe)))
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        model.bootstrap()
        if let databaseError { model.errorMessage = databaseError }
        if model.recoveredSessionCount > 0 {
            model.errorMessage = "\(model.recoveredSessionCount) session(s) were still open when MotionLab last quit "
                + "unexpectedly. They are marked as interrupted in Activity History."
        }
        if model.diagnostics.recoveredSessionCount > 0 {
            model.errorMessage = "\(model.diagnostics.recoveredSessionCount) diagnostics session(s) were still open "
                + "when MotionLab last quit unexpectedly. They are marked as interrupted in the Diagnostics Lab."
        }
        appliedLaunchAtLogin = LaunchAtLogin.isEnabled
        Task { await model.refreshTargets() }
        syncSafetyMonitors()
        observeModel()
        startPermissionPolling()
    }

    /// Re-checks Accessibility permission every second while it is missing, so the app unlocks as soon
    /// as the user switches MotionLab on in System Settings, without a relaunch or a window switch.
    private func startPermissionPolling() {
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.model.isPermissionGranted else { return }
                self.model.refreshPermission()
            }
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        model.refreshPermission()
        Task { await model.refreshTargets() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Stop every event synchronously and record the session in progress before the process exits.
        model.shutdown()
        hotkeyMonitor.stop()
        physicalInputMonitor.stop()
        controlPanel.hide()
    }

    // MARK: - Safety monitors

    /// Re-runs `syncSafetyMonitors` whenever the settings or the automation phase change.
    private func observeModel() {
        withObservationTracking {
            _ = model.settings
            _ = model.snapshot.phase
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.syncSafetyMonitors()
                self?.observeModel()
            }
        }
    }

    private func syncSafetyMonitors() {
        let settings = model.settings
        let active = model.isAutomationActive

        if settings.emergencyHotkeyEnabled { hotkeyMonitor.start() } else { hotkeyMonitor.stop() }
        if settings.stopOnPhysicalInput && active { physicalInputMonitor.start() } else { physicalInputMonitor.stop() }
        if settings.showFloatingControls && active { controlPanel.show(model: model) } else { controlPanel.hide() }

        // Launch at login is only ever changed in response to the user's own toggle.
        if appliedLaunchAtLogin != nil, settings.launchAtLogin != appliedLaunchAtLogin {
            do {
                try LaunchAtLogin.setEnabled(settings.launchAtLogin)
                appliedLaunchAtLogin = settings.launchAtLogin
            } catch {
                appliedLaunchAtLogin = LaunchAtLogin.isEnabled
                model.settings.launchAtLogin = LaunchAtLogin.isEnabled
                model.errorMessage = "Could not change the login item: \(error.localizedDescription). "
                    + "Open at login requires MotionLab to run from an app bundle (see README)."
            }
        }
    }
}

/// A small floating, non-activating panel with Pause/Resume and STOP. Because it never activates
/// MotionLab, clicking it does not take focus away from the target application.
@MainActor
final class FloatingControlPanelController {
    private var panel: NSPanel?

    func show(model: AppModel) {
        if panel == nil {
            let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 340, height: 132),
                                styleMask: [.nonactivatingPanel, .titled, .utilityWindow, .hudWindow],
                                backing: .buffered, defer: false)
            panel.title = "MotionLab"
            panel.isFloatingPanel = true
            panel.level = .floating
            panel.hidesOnDeactivate = false
            panel.becomesKeyOnlyIfNeeded = true
            panel.isReleasedWhenClosed = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.contentView = NSHostingView(rootView: FloatingControlsView().environment(model))
            if let screen = NSScreen.main?.visibleFrame {
                panel.setFrameOrigin(NSPoint(x: screen.maxX - 360, y: screen.maxY - 152))
            }
            self.panel = panel
        }
        panel?.orderFrontRegardless()
    }

    func hide() {
        panel?.orderOut(nil)
    }
}
#endif
