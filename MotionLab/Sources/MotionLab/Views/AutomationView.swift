#if os(macOS)
import MotionLabCore
import MotionLabMac
import SwiftUI

struct AutomationView: View {
    @Environment(AppModel.self) private var model
    @State private var isRefreshing = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                ScreenHeader(title: "Automation",
                             subtitle: "Choose a test application and a profile, then start a run.")
                HStack(alignment: .top, spacing: 16) {
                    VStack(spacing: 16) {
                        targetCard
                        profileCard
                    }
                    .frame(minWidth: 340, maxWidth: 440)
                    VStack(spacing: 16) {
                        liveCard
                        logCard
                    }
                }
            }
            .padding(28)
        }
        .task { await model.refreshTargets() }
    }

    // MARK: Target

    private var targetCard: some View {
        @Bindable var model = model
        return Card(title: "Test application", systemImage: "macwindow") {
            VStack(alignment: .leading, spacing: 10) {
                Text("Events are only generated while this application is frontmost, and the pointer stays inside its front window.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if model.availableTargets.isEmpty {
                    Text("No eligible applications are running.")
                        .foregroundStyle(.secondary)
                } else {
                    List(selection: $model.selectedTarget) {
                        ForEach(model.availableTargets) { target in
                        HStack(spacing: 8) {
                            AppIconView(processIdentifier: target.processIdentifier)
                            VStack(alignment: .leading, spacing: 0) {
                                Text(target.name)
                                if let bundle = target.bundleIdentifier {
                                    Text(bundle).font(.caption2).foregroundStyle(.tertiary)
                                }
                            }
                        }
                        .tag(target)
                        }
                    }
                    .listStyle(.bordered(alternatesRowBackgrounds: true))
                    .frame(height: 220)
                    .disabled(model.isAutomationActive)
                }
                HStack {
                    Button {
                        Task {
                            isRefreshing = true
                            await model.refreshTargets()
                            isRefreshing = false
                        }
                    } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                    .disabled(isRefreshing)
                    Spacer()
                    if let profile = model.selectedProfile, model.selectedTarget != nil {
                        Button("Remember for \"\(profile.name)\"") {
                            model.rememberSelectedTarget(forProfile: profile.id)
                        }
                        .help("Select this application automatically when the profile is loaded")
                    }
                }
                Text("Password managers, Keychain Access and System Settings are never offered as targets.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    // MARK: Profile

    private var profileCard: some View {
        @Bindable var model = model
        return Card(title: "Profile", systemImage: "slider.horizontal.3") {
            VStack(alignment: .leading, spacing: 10) {
                Picker("Profile", selection: $model.selectedProfileID) {
                    ForEach(model.profiles) { profile in
                        Text(profile.name).tag(Optional(profile.id))
                    }
                }
                .labelsHidden()
                .disabled(model.isAutomationActive)
                if let profile = model.selectedProfile {
                    ProfileSummary(profile: profile)
                }
            }
        }
    }

    // MARK: Live status

    private var liveCard: some View {
        let snapshot = model.snapshot
        return Card(title: "Live session", systemImage: "waveform.path.ecg") {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    StatusPill(phase: snapshot.phase, detailed: true)
                    Spacer()
                    if snapshot.phase.isActive {
                        Text("Session \(snapshot.sessionIndex) of \(snapshot.sessionCount)")
                            .foregroundStyle(.secondary)
                    }
                }
                ProgressView(value: snapshot.progress) {
                    HStack {
                        Text("Active \(Formatting.clock(snapshot.activeElapsed))")
                        Spacer()
                        Text("of \(Formatting.clock(snapshot.sessionDuration))")
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                }
                if let grace = snapshot.focusGraceRemaining {
                    Label("\(snapshot.target?.name ?? "Target") is in the background. Events are suspended; the session stops in \(Int(grace.rounded(.up))) s unless it returns.",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(Theme.warning)
                }
                if let next = snapshot.nextSessionAt, snapshot.phase == .betweenSessions {
                    Text("Next session \(next, style: .relative)")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                HStack(spacing: 24) {
                    counter("Mouse events", snapshot.counters.mouseEvents, "cursorarrow.motionlines")
                    counter("Keystrokes", snapshot.counters.keyboardEvents, "keyboard")
                    counter("Withheld", snapshot.counters.blockedKeystrokes, "hand.raised")
                }
                Divider()
                HStack {
                    AutomationControls()
                    Spacer()
                    EmergencyStopButton(compact: true)
                }
                if !model.isPermissionGranted {
                    PermissionCallout()
                } else if let blocker = model.startBlocker, !model.isAutomationActive {
                    Label(blocker, systemImage: "info.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func counter(_ title: String, _ value: Int, _ systemImage: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(title, systemImage: systemImage).font(.caption).foregroundStyle(.secondary)
            Text(Formatting.count(value))
                .font(.title2.weight(.semibold).monospacedDigit())
                .contentTransition(.numericText())
        }
    }

    // MARK: Log

    private var logCard: some View {
        Card(title: "Activity log", systemImage: "list.bullet.rectangle") {
            if model.liveLog.isEmpty {
                Text("Messages from the current run appear here.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 6) {
                            ForEach(model.liveLog) { line in
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Text(line.date, format: .dateTime.hour().minute().second())
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.tertiary)
                                    Text(line.message)
                                        .font(.callout)
                                        .foregroundStyle(line.level == .info ? Color.primary : Theme.color(for: line.level))
                                        .textSelection(.enabled)
                                }
                                .id(line.id)
                            }
                        }
                    }
                    .frame(height: 220)
                    .onChange(of: model.liveLog.last?.id) { _, newValue in
                        if let newValue {
                            withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(newValue, anchor: .bottom) }
                        }
                    }
                }
            }
        }
    }
}

/// Compact read-only description of a profile.
struct ProfileSummary: View {
    let profile: AutomationProfile

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            row("cursorarrow.motionlines", profile.mouse.isEnabled
                ? "\(profile.mouse.pattern.displayName), \(String(format: "%.1f", profile.mouse.movementDuration)) s moves, every \(String(format: "%.1f", profile.mouse.interval)) s"
                : "Pointer movement off")
            row("keyboard", profile.keyboard.isEnabled
                ? "Types \"\(profile.keyboard.testText.prefix(24))\(profile.keyboard.testText.count > 24 ? "…" : "")\" every \(String(format: "%.2f", profile.keyboard.interval)) s"
                : "Keyboard input off")
            row("calendar.badge.clock",
                "\(profile.schedule.sessionCount) × \(Formatting.shortDuration(profile.schedule.sessionDuration))"
                    + (profile.schedule.sessionCount > 1 ? ", \(Formatting.shortDuration(profile.schedule.pauseBetweenSessions)) apart" : ""))
            if let target = profile.preferredTarget {
                row("pin", "Preferred target: \(target.name)")
            }
        }
        .font(.callout)
    }

    private func row(_ systemImage: String, _ text: String) -> some View {
        Label {
            Text(text).foregroundStyle(.secondary)
        } icon: {
            Image(systemName: systemImage).foregroundStyle(Theme.accent)
        }
    }
}
#endif
