#if os(macOS)
import AppKit
import MotionLabCore
import MotionLabMac
import SwiftUI

enum Theme {
    static let accent = Color(red: 0.42, green: 0.56, blue: 1.0)
    static let danger = Color(red: 0.94, green: 0.27, blue: 0.29)
    static let success = Color(red: 0.27, green: 0.80, blue: 0.53)
    static let warning = Color(red: 0.98, green: 0.70, blue: 0.25)
    static let cardFill = Color.white.opacity(0.045)
    static let cardStroke = Color.white.opacity(0.08)
    static let secondaryText = Color.white.opacity(0.6)
    static let cornerRadius: CGFloat = 14

    static func color(for phase: EnginePhase) -> Color {
        switch phase {
        case .idle: .secondary
        case .starting, .running, .betweenSessions: success
        case .paused: warning
        }
    }

    static func color(for level: LogLevel) -> Color {
        switch level {
        case .info: .secondary
        case .warning: warning
        case .error: danger
        }
    }

    static func color(for reason: EndReason?) -> Color {
        guard let reason else { return accent }
        switch reason {
        case .completed: return success
        case .userStopped: return .secondary
        default: return reason == .emergencyStop ? danger : warning
        }
    }
}

/// Rounded card container used throughout the app.
struct Card<Content: View>: View {
    var title: String?
    var systemImage: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let title {
                Label {
                    Text(title).font(.headline)
                } icon: {
                    if let systemImage { Image(systemName: systemImage).foregroundStyle(Theme.accent) }
                }
            }
            content
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.cardFill, in: RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous).strokeBorder(Theme.cardStroke))
    }
}

struct MetricCard: View {
    let title: String
    let value: String
    let systemImage: String
    var tint: Color = Theme.accent
    var footnote: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: systemImage)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 30, height: 30)
                    .background(tint.opacity(0.15), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                Spacer()
            }
            Text(value)
                .font(.system(size: 28, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .contentTransition(.numericText())
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline).foregroundStyle(.secondary)
                if let footnote {
                    Text(footnote).font(.caption).foregroundStyle(.tertiary).lineLimit(1)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 140, alignment: .topLeading)
        .background(Theme.cardFill, in: RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous).strokeBorder(Theme.cardStroke))
        .animation(.easeOut(duration: 0.25), value: value)
    }
}

struct StatusPill: View {
    let phase: EnginePhase
    var detailed = false

    var body: some View {
        HStack(spacing: 7) {
            Circle()
                .fill(Theme.color(for: phase))
                .frame(width: 8, height: 8)
                .overlay {
                    if phase == .running {
                        Circle().stroke(Theme.color(for: phase).opacity(0.5), lineWidth: 2).scaleEffect(1.8)
                    }
                }
            Text(detailed ? phase.detailLabel : phase.statusLabel)
                .font(.callout.weight(.medium))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Theme.color(for: phase).opacity(0.14), in: Capsule())
        .animation(.easeInOut(duration: 0.2), value: phase)
    }
}

/// The prominent red STOP button. Always enabled: pressing it when idle is harmless.
struct EmergencyStopButton: View {
    @Environment(AppModel.self) private var model
    var compact = false

    var body: some View {
        Button {
            model.emergencyStop()
        } label: {
            Label(compact ? "STOP" : "EMERGENCY STOP", systemImage: "stop.fill")
                .font(compact ? .callout.weight(.bold) : .title3.weight(.heavy))
                .padding(.horizontal, compact ? 10 : 22)
                .padding(.vertical, compact ? 3 : 12)
                .frame(maxWidth: compact ? nil : .infinity)
        }
        .buttonStyle(StopButtonStyle(compact: compact, active: model.isAnythingActive))
        .help(model.isAnythingActive
              ? "Stops all automation and diagnostics immediately (⌘. in MotionLab, ⌃⌥⌘. anywhere)"
              : "Nothing is running. STOP takes effect once automation or diagnostics is running.")
        .accessibilityLabel("Emergency stop")
    }
}

private struct StopButtonStyle: ButtonStyle {
    let compact: Bool
    let active: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.white)
            .background(
                RoundedRectangle(cornerRadius: compact ? 7 : 12, style: .continuous)
                    .fill(Theme.danger.opacity(active ? 1 : 0.55))
            )
            .shadow(color: Theme.danger.opacity(active ? 0.45 : 0), radius: compact ? 4 : 12)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// Shown wherever Start is blocked by missing Accessibility permission, with the fix one click away.
/// Disappears by itself as soon as permission is granted (the app checks every second).
struct PermissionCallout: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("MotionLab needs Accessibility permission to send test events.",
                  systemImage: "exclamationmark.triangle.fill")
                .font(.callout.weight(.semibold))
                .foregroundStyle(Theme.warning)
            Text("Click Grant Access, then turn on MotionLab in System Settings > Privacy & Security > "
                 + "Accessibility. If MotionLab is already listed and switched on but this message stays, "
                 + "the entry belongs to an older build: click Reset and Grant Again.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Grant Access…") {
                    AccessibilityPermission.request()
                    AccessibilityPermission.openSystemSettings()
                }
                .buttonStyle(.borderedProminent)
                Button("Reset and Grant Again") { AccessibilityPermission.resetAndRequest() }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.warning.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
    }
}

/// Start / Pause / Resume / Stop controls.
struct AutomationControls: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let phase = model.snapshot.phase
        HStack(spacing: 10) {
            if phase == .idle {
                Button {
                    Task { await model.startAutomation() }
                } label: {
                    Label("Start", systemImage: "play.fill").frame(minWidth: 90)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(model.startBlocker != nil)
                .help(model.startBlocker ?? "Start automation in the selected test application")
            } else {
                if phase.isPaused {
                    Button {
                        model.resumeAutomation()
                    } label: {
                        Label("Resume", systemImage: "play.fill").frame(minWidth: 90)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                } else {
                    Button {
                        model.pauseAutomation()
                    } label: {
                        Label("Pause", systemImage: "pause.fill").frame(minWidth: 90)
                    }
                    .controlSize(.large)
                    .disabled(phase == .starting)
                }
                Button {
                    model.stopAutomation()
                } label: {
                    Label("Stop", systemImage: "stop.fill").frame(minWidth: 80)
                }
                .controlSize(.large)
            }
        }
    }
}

/// Banner shown on every screen while automation is active, so it is never hidden.
struct ActiveAutomationBanner: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let snapshot = model.snapshot
        HStack(spacing: 12) {
            Image(systemName: "dot.radiowaves.left.and.right")
                .foregroundStyle(Theme.color(for: snapshot.phase))
                .symbolEffect(.pulse, isActive: snapshot.phase == .running)
            VStack(alignment: .leading, spacing: 2) {
                Text("Synthetic input \(snapshot.phase.isPaused ? "paused" : "active") in \(snapshot.target?.name ?? "target")")
                    .font(.callout.weight(.semibold))
                Text(bannerDetail(snapshot))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            AutomationControls()
            EmergencyStopButton(compact: true)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(Theme.color(for: snapshot.phase).opacity(0.10))
        .overlay(alignment: .bottom) { Divider() }
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    private func bannerDetail(_ snapshot: EngineSnapshot) -> String {
        var parts = ["Profile \"\(snapshot.profileName ?? "")\"",
                     "session \(snapshot.sessionIndex) of \(snapshot.sessionCount)"]
        if let grace = snapshot.focusGraceRemaining {
            parts.append("target not frontmost: stopping in \(Int(grace.rounded(.up))) s")
        }
        return parts.joined(separator: " · ")
    }
}

struct EmptyStateView: View {
    let title: String
    let systemImage: String
    let message: String

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(.tertiary)
            Text(title).font(.headline)
            Text(message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(30)
    }
}

/// App icon for a running application, looked up by process identifier.
struct AppIconView: View {
    let processIdentifier: Int32
    var size: CGFloat = 22

    var body: some View {
        if let icon = NSRunningApplication(processIdentifier: processIdentifier)?.icon {
            Image(nsImage: icon).resizable().frame(width: size, height: size)
        } else {
            Image(systemName: "app.dashed").frame(width: size, height: size)
        }
    }
}

struct ScreenHeader: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.largeTitle.weight(.semibold))
            Text(subtitle).font(.callout).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
#endif
