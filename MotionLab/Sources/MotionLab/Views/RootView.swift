#if os(macOS)
import AppKit
import MotionLabCore
import SwiftUI

enum SidebarItem: String, CaseIterable, Identifiable {
    case dashboard, automation, profiles, history, diagnostics, settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dashboard: "Dashboard"
        case .automation: "Automation"
        case .profiles: "Profiles"
        case .history: "Activity History"
        case .diagnostics: "Diagnostics Lab"
        case .settings: "Settings"
        }
    }

    var systemImage: String {
        switch self {
        case .dashboard: "square.grid.2x2"
        case .automation: "cursorarrow.motionlines"
        case .profiles: "slider.horizontal.3"
        case .history: "clock.arrow.circlepath"
        case .diagnostics: "waveform.path.ecg"
        case .settings: "gearshape"
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @State private var selection: SidebarItem? = .dashboard

    var body: some View {
        NavigationSplitView {
            SidebarView(selection: $selection)
                .navigationSplitViewColumnWidth(min: 200, ideal: 220, max: 260)
        } detail: {
            VStack(spacing: 0) {
                if model.isAutomationActive {
                    ActiveAutomationBanner()
                }
                if model.diagnostics.isActive {
                    DiagnosticsBanner()
                }
                detail
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .animation(.easeInOut(duration: 0.25), value: model.isAnythingActive)
        }
        .toolbar {
            ToolbarItem(placement: .principal) {
                StatusPill(phase: model.snapshot.phase, detailed: true)
            }
            ToolbarItem(placement: .primaryAction) {
                EmergencyStopButton(compact: true)
            }
        }
        .sheet(isPresented: consentBinding) {
            ConsentView()
                .interactiveDismissDisabled()
        }
        .alert("MotionLab", isPresented: errorBinding) {
            Button("OK", role: .cancel) { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    @ViewBuilder
    private var detail: some View {
        switch selection ?? .dashboard {
        case .dashboard: DashboardView(selection: $selection)
        case .automation: AutomationView()
        case .profiles: ProfilesView()
        case .history: HistoryView()
        case .diagnostics: DiagnosticsLabView()
        case .settings: SettingsView()
        }
    }

    private var consentBinding: Binding<Bool> {
        Binding(get: { !model.settings.hasAcceptedUsagePolicy }, set: { _ in })
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })
    }
}

struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @Binding var selection: SidebarItem?

    var body: some View {
        List(selection: $selection) {
            Section {
                ForEach(SidebarItem.allCases) { item in
                    Label(item.title, systemImage: item.systemImage)
                        .tag(item)
                }
            } header: {
                Text("MotionLab")
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                Divider()
                HStack {
                    StatusPill(phase: model.snapshot.phase)
                    Spacer()
                }
                if !model.isPermissionGranted {
                    Label("Accessibility permission needed", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(Theme.warning)
                }
                EmergencyStopButton()
            }
            .padding(12)
        }
    }
}

/// First-launch notice. Automation cannot be started until it is accepted.
struct ConsentView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                Image(systemName: "cursorarrow.motionlines")
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 56, height: 56)
                    .background(Theme.accent.opacity(0.15), in: RoundedRectangle(cornerRadius: 14))
                VStack(alignment: .leading) {
                    Text("Welcome to MotionLab").font(.title2.weight(.semibold))
                    Text("Synthetic input for authorised UI testing").foregroundStyle(.secondary)
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                bullet("MotionLab generates synthetic pointer movement and keystrokes in one application you select.")
                bullet("Only use it with applications and accounts you are authorised to test.")
                bullet("Every event is tagged as synthetic. MotionLab must not be used to simulate a person's presence or activity (for example, to appear active to monitoring or attendance software).")
                bullet("Keystrokes are never sent to password fields, and automation stops when the test application quits or stays in the background.")
                bullet("Emergency stop: the red STOP button, ⌘. inside MotionLab, or ⌃⌥⌘. from anywhere.")
                bullet("Nothing runs in the background or at login unless you turn it on, and quitting MotionLab stops everything.")
            }
            HStack {
                Button("Quit") { NSApp.terminate(nil) }
                Spacer()
                Button("I Understand and Agree") { model.acceptUsagePolicy() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(28)
        .frame(width: 560)
    }

    private func bullet(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.accent).font(.callout)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Content of the floating, non-activating control panel.
struct FloatingControlsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let snapshot = model.snapshot
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                StatusPill(phase: snapshot.phase, detailed: true)
                Spacer()
                Text("\(snapshot.counters.mouseEvents + snapshot.counters.keyboardEvents) events")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            ProgressView(value: snapshot.progress)
            HStack {
                if snapshot.phase.isPaused {
                    Button("Resume") { model.resumeAutomation() }
                } else {
                    Button("Pause") { model.pauseAutomation() }
                }
                Spacer()
                EmergencyStopButton(compact: true)
            }
        }
        .padding(14)
        .frame(width: 340)
    }
}
#endif
