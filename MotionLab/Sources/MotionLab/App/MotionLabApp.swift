#if os(macOS)
import AppKit
import MotionLabCore
import MotionLabMac
import SwiftUI

@main
struct MotionLabApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        // A single main window. Closing it quits MotionLab, which stops all automation.
        Window("MotionLab", id: "main") {
            RootView()
                .environment(appDelegate.model)
                .frame(minWidth: 1000, minHeight: 660)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
        }
        .defaultSize(width: 1180, height: 760)
        .windowToolbarStyle(.unified)
        .commands {
            AutomationCommands(model: appDelegate.model)
        }

        // The Diagnostics Lab's dedicated target. Diagnostics events are only ever sent here.
        Window("MotionLab Test Window", id: "test-window") {
            TestWindowView(probe: appDelegate.testWindowProbe)
                .environment(appDelegate.model)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
        }
        .defaultSize(width: 900, height: 600)

        // Always-visible status item: automation is never hidden from the user.
        MenuBarExtra {
            MenuBarContent()
                .environment(appDelegate.model)
        } label: {
            MenuBarLabel(model: appDelegate.model)
        }
    }
}

struct AutomationCommands: Commands {
    let model: AppModel

    var body: some Commands {
        CommandMenu("Automation") {
            Button("Start") { Task { await model.startAutomation() } }
                .keyboardShortcut("r", modifiers: [.command])
                .disabled(model.startBlocker != nil)
            Button(model.snapshot.phase.isPaused ? "Resume" : "Pause") {
                model.snapshot.phase.isPaused ? model.resumeAutomation() : model.pauseAutomation()
            }
            .keyboardShortcut("p", modifiers: [.command, .shift])
            .disabled(!model.isAutomationActive)
            Divider()
            Button("Emergency Stop") { model.emergencyStop() }
                .keyboardShortcut(".", modifiers: [.command])
        }
    }
}

struct MenuBarLabel: View {
    let model: AppModel

    var body: some View {
        Image(systemName: model.isAutomationActive ? "cursorarrow.motionlines.click"
              : model.diagnostics.isActive ? "waveform.path.ecg" : "cursorarrow.rays")
    }
}

struct MenuBarContent: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Text("MotionLab: \(model.snapshot.phase.detailLabel)")
        if let target = model.snapshot.target, model.isAutomationActive {
            Text("Target: \(target.name)")
        }
        if model.diagnostics.isActive {
            Text("Diagnostics: \(model.diagnostics.snapshot.phase.label)")
        }
        Divider()
        if model.isAutomationActive {
            Button(model.snapshot.phase.isPaused ? "Resume" : "Pause") {
                model.snapshot.phase.isPaused ? model.resumeAutomation() : model.pauseAutomation()
            }
        }
        Button("Emergency Stop (\(EmergencyHotkeyMonitor.displayString))") { model.emergencyStop() }
        Divider()
        Button("Show MotionLab") {
            NSApp.activate()
            NSApp.windows.first { $0.canBecomeMain }?.makeKeyAndOrderFront(nil)
        }
        Button("Quit MotionLab") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}
#else
// MotionLab is a macOS application. On other platforms only MotionLabCore (and its tests) is useful.
@main
enum MotionLabUnsupportedPlatform {
    static func main() {
        print("MotionLab requires macOS 14 or later. Run `swift test` to exercise MotionLabCore on this platform.")
    }
}
#endif
