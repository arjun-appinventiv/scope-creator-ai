#if os(macOS)
import AppKit
import MotionLabCore
import MotionLabMac
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                LabeledContent("Accessibility") {
                    if model.isPermissionGranted {
                        Label("Granted", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.success)
                    } else {
                        Label("Not granted", systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning)
                    }
                }
                HStack {
                    Button("Request Permission") {
                        AccessibilityPermission.request()
                        model.refreshPermission()
                    }
                    Button("Open System Settings") { AccessibilityPermission.openSystemSettings() }
                    Button("Check Again") { model.refreshPermission() }
                    Button("Reset and Grant Again") { AccessibilityPermission.resetAndRequest() }
                        .help("Use this if MotionLab is switched on in System Settings but still shows Not granted. "
                              + "A rebuilt copy needs its permission granted again.")
                }
            } header: {
                Text("Permissions")
            } footer: {
                Text("Accessibility permission lets MotionLab post test events, read the target window's position, and check what has keyboard focus so it never types into a password field. Each locally rebuilt copy of MotionLab must be granted permission again.")
            }

            Section {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Focus-loss grace period")
                        Spacer()
                        Text(model.settings.focusLossGracePeriod == 0
                             ? "Strict: stop immediately"
                             : "\(Int(model.settings.focusLossGracePeriod)) s")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: $model.settings.focusLossGracePeriod, in: AppSettings.gracePeriodRange, step: 1)
                }
                Toggle("Emergency stop hotkey (\(EmergencyHotkeyMonitor.displayString)) works from any app",
                       isOn: $model.settings.emergencyHotkeyEnabled)
                Toggle("Stop when I use the mouse or keyboard", isOn: $model.settings.stopOnPhysicalInput)
                Toggle("Show floating controls while running", isOn: $model.settings.showFloatingControls)
            } header: {
                Text("Safety")
            } footer: {
                Text("Events stop the instant the test application leaves the foreground. If it does not come back within the grace period, the session ends and is logged as interrupted. Quitting the test application always ends the session.")
            }

            Section {
                Toggle("Open MotionLab at login", isOn: $model.settings.launchAtLogin)
            } header: {
                Text("Startup")
            } footer: {
                Text("Off by default and never enabled automatically. Opening at login only shows the window; automation never starts without you pressing Start.")
            }

            Section("Data") {
                LabeledContent("Database") {
                    Text((try? DatabaseLocation.defaultURL().path) ?? "Unavailable")
                        .textSelection(.enabled)
                        .font(.caption.monospaced())
                        .lineLimit(2)
                }
                HStack {
                    Button("Show in Finder") {
                        if let url = try? DatabaseLocation.defaultURL() {
                            NSWorkspace.shared.activateFileViewerSelecting([url])
                        }
                    }
                }
            }

            Section("About") {
                LabeledContent("Synthetic event marker",
                               value: String(format: "0x%llX", SyntheticEventMarker.userData))
                Text("Every event MotionLab posts carries this value in its source user-data field, so any observer can identify it as synthetic.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Review authorised-use notice") {
                    model.settings.hasAcceptedUsagePolicy = false
                }
                .disabled(model.isAutomationActive)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Settings")
        .onAppear { model.refreshPermission() }
    }
}
#endif
