#if os(macOS)
import MotionLabCore
import SwiftUI

struct HistoryView: View {
    @Environment(AppModel.self) private var model
    @State private var filter: HistoryFilter = .all
    @State private var selectedID: SessionRecord.ID?
    @State private var confirmClear = false

    var body: some View {
        let sessions = filter.apply(to: model.sessions)
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .bottom) {
                ScreenHeader(title: "Activity History",
                             subtitle: "\(model.summary.totalSessions) sessions · \(Formatting.shortDuration(model.summary.totalActiveTime)) active · stored locally in SQLite")
                Picker("Filter", selection: $filter) {
                    ForEach(HistoryFilter.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 280)
                Button("Clear…", role: .destructive) { confirmClear = true }
                    .disabled(model.sessions.isEmpty)
            }

            if sessions.isEmpty {
                EmptyStateView(title: "No sessions", systemImage: "clock",
                               message: "Sessions you run are recorded here with their duration, event counts and any interruptions.")
            } else {
                VSplitView {
                    Table(sessions, selection: $selectedID) {
                        TableColumn("Started") { session in
                            Text(session.startedAt, format: .dateTime.year().month().day().hour().minute().second())
                        }
                        .width(min: 150, ideal: 170)
                        TableColumn("Profile", value: \.profileName)
                        TableColumn("Target", value: \.targetName)
                        TableColumn("Duration") { session in
                            Text(Formatting.clock(session.duration)).monospacedDigit()
                        }
                        .width(70)
                        TableColumn("Mouse") { session in
                            Text(Formatting.count(session.counters.mouseEvents)).monospacedDigit()
                        }
                        .width(70)
                        TableColumn("Keys") { session in
                            Text(Formatting.count(session.counters.keyboardEvents)).monospacedDigit()
                        }
                        .width(60)
                        TableColumn("Outcome") { session in
                            HStack(spacing: 6) {
                                Circle().fill(Theme.color(for: session.endReason)).frame(width: 7, height: 7)
                                Text(session.endReason?.displayName ?? "In progress")
                            }
                        }
                        .width(min: 130, ideal: 160)
                    }
                    .frame(minHeight: 220)
                    .contextMenu(forSelectionType: SessionRecord.ID.self) { ids in
                        Button("Delete Session", role: .destructive) {
                            ids.forEach { model.deleteSession(id: $0) }
                        }
                    }

                    SessionDetailView(session: sessions.first { $0.id == selectedID })
                        .frame(minHeight: 160)
                }
            }
        }
        .padding(28)
        .onAppear { model.reloadHistory() }
        .confirmationDialog("Clear all finished sessions?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear History", role: .destructive) {
                model.clearHistory()
                selectedID = nil
            }
        } message: {
            Text("This permanently deletes the session records and their logs. Profiles are not affected.")
        }
    }
}

struct SessionDetailView: View {
    @Environment(AppModel.self) private var model
    let session: SessionRecord?

    var body: some View {
        if let session {
            let entries = model.logEntries(for: session.id)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 28) {
                        detail("Profile", session.profileName)
                        detail("Target", session.targetName)
                        detail("Started", session.startedAt.formatted(date: .abbreviated, time: .standard))
                        detail("Ended", session.endedAt?.formatted(date: .abbreviated, time: .standard) ?? "—")
                        detail("Withheld keystrokes", Formatting.count(session.counters.blockedKeystrokes))
                    }
                    if let error = session.errorMessage {
                        Label(error, systemImage: "xmark.octagon.fill")
                            .foregroundStyle(Theme.danger)
                            .textSelection(.enabled)
                    }
                    Text("Errors and interruptions").font(.headline)
                    if entries.isEmpty {
                        Text("No log entries.").foregroundStyle(.secondary)
                    }
                    ForEach(entries) { entry in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(entry.timestamp, format: .dateTime.hour().minute().second())
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.tertiary)
                            Text(entry.level.rawValue.uppercased())
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(Theme.color(for: entry.level))
                                .frame(width: 60, alignment: .leading)
                            Text(entry.message).textSelection(.enabled)
                        }
                        .font(.callout)
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Theme.cardFill)
        } else {
            EmptyStateView(title: "Select a session", systemImage: "sidebar.squares.left",
                           message: "Choose a session above to see its log.")
        }
    }

    private func detail(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value)
        }
    }
}
#endif
