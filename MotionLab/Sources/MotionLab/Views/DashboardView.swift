#if os(macOS)
import MotionLabCore
import SwiftUI

struct DashboardView: View {
    @Environment(AppModel.self) private var model
    @Binding var selection: SidebarItem?

    private let columns = [GridItem(.adaptive(minimum: 200, maximum: 400), spacing: 16)]

    var body: some View {
        let metrics = model.metrics
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                ScreenHeader(title: "Dashboard", subtitle: "Live automation status and lifetime totals.")

                LazyVGrid(columns: columns, spacing: 16) {
                    MetricCard(title: "Automation status", value: metrics.status,
                               systemImage: "dot.radiowaves.left.and.right",
                               tint: Theme.color(for: model.snapshot.phase), footnote: metrics.detail)
                    sessionDurationCard(metrics)
                    MetricCard(title: "Mouse events", value: Formatting.count(metrics.totalMouseEvents),
                               systemImage: "cursorarrow.motionlines", footnote: "All sessions")
                    MetricCard(title: "Keyboard events", value: Formatting.count(metrics.totalKeyboardEvents),
                               systemImage: "keyboard", footnote: "Keystrokes, all sessions")
                    MetricCard(title: "Completed sessions", value: Formatting.count(metrics.completedSessions),
                               systemImage: "checkmark.seal", tint: Theme.success,
                               footnote: "\(metrics.totalSessions) total")
                    MetricCard(title: "Current profile", value: metrics.profileName ?? "None",
                               systemImage: "slider.horizontal.3", tint: .purple,
                               footnote: model.snapshot.target?.name ?? model.selectedTarget?.name ?? "No target selected")
                }

                HStack(alignment: .top, spacing: 16) {
                    quickControls
                    recentSessions
                }
            }
            .padding(28)
        }
    }

    private func sessionDurationCard(_ metrics: DashboardMetrics) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let elapsed = metrics.currentSessionStartedAt.map { context.date.timeIntervalSince($0) } ?? 0
            MetricCard(title: "Current session", value: Formatting.clock(elapsed), systemImage: "timer",
                       tint: .teal,
                       footnote: metrics.currentSessionStartedAt == nil
                           ? "No session running"
                           : "Active \(Formatting.clock(metrics.currentSessionActiveTime)) of \(Formatting.clock(model.snapshot.sessionDuration))")
        }
    }

    private var quickControls: some View {
        Card(title: "Quick controls", systemImage: "play.circle") {
            VStack(alignment: .leading, spacing: 12) {
                LabeledContent("Profile", value: model.selectedProfile?.name ?? "None")
                LabeledContent("Test application") {
                    if let target = model.selectedTarget {
                        HStack(spacing: 6) {
                            AppIconView(processIdentifier: target.processIdentifier, size: 16)
                            Text(target.name)
                        }
                    } else {
                        Button("Choose…") { selection = .automation }
                            .buttonStyle(.link)
                    }
                }
                if !model.isPermissionGranted {
                    PermissionCallout()
                } else if let blocker = model.startBlocker, !model.isAutomationActive {
                    Label(blocker, systemImage: "info.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if model.isAutomationActive {
                    ProgressView(value: model.snapshot.progress) {
                        Text("Session \(model.snapshot.sessionIndex) of \(model.snapshot.sessionCount)")
                            .font(.caption)
                    }
                }
                AutomationControls()
            }
        }
        .frame(maxWidth: 420)
    }

    private var recentSessions: some View {
        Card(title: "Recent sessions", systemImage: "clock.arrow.circlepath") {
            let recent = model.sessions.filter(\.isFinished).prefix(6)
            if recent.isEmpty {
                Text("No sessions yet. Start automation to see results here.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 8) {
                    ForEach(Array(recent)) { session in
                        HStack {
                            Circle().fill(Theme.color(for: session.endReason)).frame(width: 7, height: 7)
                            VStack(alignment: .leading, spacing: 1) {
                                Text("\(session.profileName) → \(session.targetName)").lineLimit(1)
                                Text(session.startedAt, format: .dateTime.month().day().hour().minute())
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(Formatting.clock(session.duration)).monospacedDigit()
                            Text(session.endReason?.displayName ?? "")
                                .font(.caption)
                                .foregroundStyle(Theme.color(for: session.endReason))
                                .frame(width: 130, alignment: .trailing)
                        }
                        .font(.callout)
                    }
                    Button("Open Activity History") { selection = .history }
                        .buttonStyle(.link)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
        }
    }
}
#endif
