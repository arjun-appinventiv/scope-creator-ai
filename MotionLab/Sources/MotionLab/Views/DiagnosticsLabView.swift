#if os(macOS)
import Charts
import MotionLabCore
import SwiftUI

/// Generates tagged events into MotionLab's own Test Window and compares what was generated
/// with what the window received.
struct DiagnosticsLabView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let model = app.diagnostics
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                ScreenHeader(title: "Diagnostics Lab",
                             subtitle: "Measure event delivery and latency into MotionLab's own Test Window.")
                HStack(alignment: .top, spacing: 16) {
                    planCard(model)
                    liveCard(model)
                }
                let report = shownReport(model)
                classification(model, report: report)
                if model.isActive || report != nil {
                    HStack(alignment: .top, spacing: 16) {
                        livePerformance(model, report: report)
                        liveMonitor(model)
                    }
                }
                if let report {
                    metrics(report, model: model)
                    charts(report)
                    perKindTable(report)
                    sessionEventsCard(report)
                }
                historyCard(model)
                if model.comparison.count >= 2 {
                    comparisonCard(model.comparison)
                }
            }
            .padding(24)
        }
    }

    /// The live report during a session, otherwise the selected session's report.
    private func shownReport(_ model: DiagnosticsModel) -> DiagnosticsReport? {
        model.isActive ? model.liveReport : model.selectedReport
    }

    // MARK: - Plan and controls

    private func planCard(_ model: DiagnosticsModel) -> some View {
        @Bindable var model = model
        return Card(title: "Session plan", systemImage: "slider.horizontal.3") {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    ForEach(DiagnosticEventKind.allCases) { kind in
                        Toggle(isOn: kindBinding(kind, model: model)) {
                            Label(kind.displayName, systemImage: kind.systemImage)
                        }
                        .toggleStyle(.button)
                    }
                }
                LabeledSlider(title: "Duration", value: $model.plan.duration, range: DiagnosticPlan.durationRange,
                              step: 5, format: { Formatting.shortDuration($0) })
                LabeledSlider(title: "Rate", value: $model.plan.eventsPerSecond, range: DiagnosticPlan.rateRange,
                              step: 1, format: { "\(Int($0)) events/s" })
                LabeledSlider(title: "Settle time", value: $model.plan.settleTime, range: DiagnosticPlan.settleRange,
                              step: 0.5, format: { String(format: "%.1f s", $0) })
                Text("About \(Formatting.count(model.plan.expectedEventCount)) events. Clicks and scrolls are posted "
                     + "only where the Test Window is the frontmost window; keys go to MotionLab only.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack {
                    Button("Open Test Window") { openWindow(id: "test-window") }
                    Spacer()
                    if model.isActive {
                        Button("Stop") { model.stop() }
                    } else {
                        Button("Start Session") {
                            openWindow(id: "test-window")
                            Task { await model.start() }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(blocker(model) != nil)
                    }
                }
                if !app.isPermissionGranted {
                    PermissionCallout()
                } else if let blocker = blocker(model), !model.isActive {
                    Label(blocker, systemImage: "info.circle")
                        .font(.caption)
                        .foregroundStyle(Theme.warning)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    /// The Test Window being closed is not a blocker here: Start opens it.
    private func blocker(_ model: DiagnosticsModel) -> String? {
        let blocker = model.startBlocker
        return blocker == "Open the Test Window first." ? nil : blocker
    }

    private func kindBinding(_ kind: DiagnosticEventKind, model: DiagnosticsModel) -> Binding<Bool> {
        Binding(get: { model.plan.kinds.contains(kind) }, set: { on in
            if on { model.plan.kinds.insert(kind) } else { model.plan.kinds.remove(kind) }
        })
    }

    private func liveCard(_ model: DiagnosticsModel) -> some View {
        let snapshot = model.snapshot
        return Card(title: "Live", systemImage: "waveform.path.ecg") {
            VStack(alignment: .leading, spacing: 10) {
                DiagnosticsPhasePill(phase: snapshot.phase)
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                    GridRow {
                        Text("Generated").foregroundStyle(.secondary)
                        Text(Formatting.count(snapshot.generated)).monospacedDigit()
                    }
                    GridRow {
                        Text("Received").foregroundStyle(.secondary)
                        Text(Formatting.count(model.receivedTotal)).monospacedDigit()
                    }
                    GridRow {
                        Text("Started").foregroundStyle(.secondary)
                        Text(snapshot.startedAt.map { Formatting.eventTime($0) } ?? "n/a").monospacedDigit()
                    }
                    GridRow {
                        Text("Last generated").foregroundStyle(.secondary)
                        Text(snapshot.lastGeneratedAt.map { Formatting.eventTime($0) } ?? "n/a").monospacedDigit()
                    }
                    GridRow {
                        Text("Last received").foregroundStyle(.secondary)
                        Text(model.lastReceivedAt.map { Formatting.eventTime($0) } ?? "n/a").monospacedDigit()
                    }
                }
                .font(.callout)
                if let plan = snapshot.plan, let started = snapshot.startedAt, snapshot.phase == .generating {
                    TimelineView(.periodic(from: .now, by: 0.5)) { context in
                        ProgressView(value: min(1, context.date.timeIntervalSince(started) / plan.duration))
                    }
                }
                if let message = snapshot.lastMessage {
                    Text(message).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: 300)
    }

    // MARK: - Metrics

    private func metrics(_ report: DiagnosticsReport, model: DiagnosticsModel) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 12)], spacing: 12) {
            MetricCard(title: "Delivery rate", value: Formatting.percent(report.deliveryRate),
                       systemImage: "checkmark.seal", tint: deliveryTint(report.deliveryRate),
                       footnote: "\(Formatting.count(report.delivered)) of \(Formatting.count(report.posted)) posted")
            MetricCard(title: "Mean latency", value: Formatting.milliseconds(report.meanLatencyMs),
                       systemImage: "stopwatch",
                       footnote: "median \(Formatting.milliseconds(report.medianLatencyMs)), "
                           + "p95 \(Formatting.milliseconds(report.p95LatencyMs))")
            MetricCard(title: "Dispatch latency", value: Formatting.milliseconds(report.meanDispatchLatencyMs),
                       systemImage: "paperplane",
                       footnote: "generated to dispatched, p95 \(Formatting.milliseconds(report.p95DispatchLatencyMs))")
            MetricCard(title: "Delivery latency", value: Formatting.milliseconds(report.meanDeliveryLatencyMs),
                       systemImage: "tray.and.arrow.down",
                       footnote: "dispatched to received, p95 \(Formatting.milliseconds(report.p95DeliveryLatencyMs))")
            MetricCard(title: "Generated", value: Formatting.count(report.generated), systemImage: "arrow.up.circle",
                       footnote: "\(Formatting.count(report.posted)) posted")
            MetricCard(title: "Received", value: Formatting.count(report.receivedTotal),
                       systemImage: "arrow.down.circle",
                       footnote: "\(Formatting.count(report.independentInput)) independent input")
            MetricCard(title: "Missing", value: Formatting.count(report.missing), systemImage: "questionmark.circle",
                       tint: report.missing > 0 ? Theme.warning : Theme.accent,
                       footnote: model.isActive ? "\(Formatting.count(report.inFlight)) in flight" : "posted, never received")
            MetricCard(title: "Rejected", value: Formatting.count(report.rejected), systemImage: "hand.raised",
                       tint: report.rejected > 0 ? Theme.warning : Theme.accent, footnote: "withheld by safety checks")
            MetricCard(title: "Failed", value: Formatting.count(report.failed), systemImage: "xmark.octagon",
                       tint: report.failed > 0 ? Theme.danger : Theme.accent, footnote: "refused by macOS")
            MetricCard(title: "Duplicates", value: Formatting.count(report.duplicates), systemImage: "square.on.square",
                       footnote: "received more than once")
        }
    }

    private func deliveryTint(_ rate: Double?) -> Color {
        guard let rate else { return Theme.accent }
        return rate >= 0.99 ? Theme.success : rate >= 0.9 ? Theme.warning : Theme.danger
    }

    // MARK: - Charts

    private func charts(_ report: DiagnosticsReport) -> some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 16), GridItem(.flexible(), spacing: 16)], spacing: 16) {
            Card(title: "Generated vs received by type", systemImage: "chart.bar") {
                Chart {
                    ForEach(report.perKind) { stats in
                        BarMark(x: .value("Type", stats.kind.displayName), y: .value("Events", stats.posted))
                            .foregroundStyle(by: .value("Log", "Posted"))
                            .position(by: .value("Log", "Posted"))
                        BarMark(x: .value("Type", stats.kind.displayName), y: .value("Events", stats.delivered))
                            .foregroundStyle(by: .value("Log", "Delivered"))
                            .position(by: .value("Log", "Delivered"))
                    }
                }
                .chartForegroundStyleScale(["Posted": Theme.accent, "Delivered": Theme.success])
                .frame(height: 200)
            }
            Card(title: "Events per second", systemImage: "chart.xyaxis.line") {
                Chart {
                    ForEach(report.timeline) { point in
                        LineMark(x: .value("Second", point.second), y: .value("Events", point.generated))
                            .foregroundStyle(by: .value("Log", "Generated"))
                        LineMark(x: .value("Second", point.second), y: .value("Events", point.received))
                            .foregroundStyle(by: .value("Log", "Received"))
                    }
                }
                .chartForegroundStyleScale(["Generated": Theme.accent, "Received": Theme.success])
                .chartXAxisLabel("Seconds since start")
                .frame(height: 200)
            }
            Card(title: "Processing latency", systemImage: "stopwatch") {
                Chart {
                    ForEach(report.latencySamples) { sample in
                        PointMark(x: .value("Time", sample.offset), y: .value("Latency (ms)", sample.latencyMs))
                            .foregroundStyle(by: .value("Type", sample.kind.displayName))
                            .symbolSize(14)
                    }
                    if let mean = report.meanLatencyMs {
                        RuleMark(y: .value("Mean", mean))
                            .foregroundStyle(Theme.warning)
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                            .annotation(position: .top, alignment: .leading) {
                                Text("mean \(Formatting.milliseconds(mean))").font(.caption2)
                            }
                    }
                }
                .chartXAxisLabel("Seconds since start")
                .chartYAxisLabel("ms")
                .frame(height: 200)
            }
            Card(title: "Outcome of generated events", systemImage: "chart.pie") {
                let slices = outcomeSlices(report)
                if slices.allSatisfy({ $0.count == 0 }) {
                    Text("No events yet.").foregroundStyle(.secondary).frame(height: 200)
                } else {
                    Chart(slices, id: \.name) { slice in
                        SectorMark(angle: .value("Events", slice.count), innerRadius: .ratio(0.6), angularInset: 1)
                            .foregroundStyle(by: .value("Outcome", slice.name))
                    }
                    .chartForegroundStyleScale(["Delivered": Theme.success, "In flight": Theme.accent,
                                                "Missing": Theme.warning, "Rejected": Color.orange,
                                                "Failed": Theme.danger])
                    .frame(height: 200)
                }
            }
        }
    }

    private func outcomeSlices(_ report: DiagnosticsReport) -> [(name: String, count: Int)] {
        [("Delivered", report.delivered), ("In flight", report.inFlight), ("Missing", report.missing),
         ("Rejected", report.rejected), ("Failed", report.failed)]
    }

    private func perKindTable(_ report: DiagnosticsReport) -> some View {
        Card(title: "By event type", systemImage: "tablecells") {
            Grid(alignment: .trailing, horizontalSpacing: 18, verticalSpacing: 6) {
                GridRow {
                    Text("Type").gridColumnAlignment(.leading)
                    Text("Generated"); Text("Posted"); Text("Received"); Text("Delivered")
                    Text("Missing"); Text("Rejected"); Text("Failed"); Text("Rate"); Text("Mean latency")
                    Text("P95 latency"); Text("Mean delivery"); Text("P95 delivery")
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                Divider()
                ForEach(report.perKind) { stats in
                    GridRow {
                        Label(stats.kind.displayName, systemImage: stats.kind.systemImage)
                        Text(Formatting.count(stats.generated))
                        Text(Formatting.count(stats.posted))
                        Text(Formatting.count(stats.received))
                        Text(Formatting.count(stats.delivered))
                        Text(Formatting.count(stats.missing))
                        Text(Formatting.count(stats.rejected))
                        Text(Formatting.count(stats.failed))
                        Text(Formatting.percent(stats.deliveryRate))
                        Text(Formatting.milliseconds(stats.meanLatencyMs))
                        Text(Formatting.milliseconds(stats.p95LatencyMs))
                        Text(Formatting.milliseconds(stats.meanDeliveryLatencyMs))
                        Text(Formatting.milliseconds(stats.p95DeliveryLatencyMs))
                    }
                    .monospacedDigit()
                }
            }
            .font(.callout)
        }
    }

    // MARK: - Event classification

    /// One tile per event type: mouse movement, clicks, scrolling and keyboard, kept separate.
    private func classification(_ model: DiagnosticsModel, report: DiagnosticsReport?) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 12)], spacing: 12) {
            ForEach(DiagnosticEventKind.allCases) { kind in
                let stats = report?.perKind.first { $0.kind == kind }
                KindTile(kind: kind,
                         generated: model.isActive ? model.snapshot.generatedByKind[kind] ?? 0 : stats?.generated ?? 0,
                         received: model.isActive || report == nil ? model.receivedCounts[kind] ?? 0 : stats?.received ?? 0,
                         rate: model.isActive ? model.liveRates.receivedByKind[kind] : nil,
                         stats: stats)
            }
        }
    }

    // MARK: - Live performance

    private func livePerformance(_ model: DiagnosticsModel, report: DiagnosticsReport?) -> some View {
        let rates = model.liveRates
        let snapshot = model.snapshot
        return Card(title: "Live performance", systemImage: "speedometer") {
            VStack(alignment: .leading, spacing: 10) {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                    rateRow("Generated", rates.generated)
                    rateRow("Dispatched", rates.dispatched)
                    rateRow("Received", rates.received)
                    rateRow("Delivery failures", rates.failures, alert: rates.failures > 0)
                    Divider().gridCellColumns(2)
                    GridRow {
                        Text("Latency, last \(DiagnosticsAggregator.recentSampleCount)").foregroundStyle(.secondary)
                        Text("mean \(Formatting.milliseconds(report?.recentMeanLatencyMs)), "
                             + "p95 \(Formatting.milliseconds(report?.recentP95LatencyMs))").monospacedDigit()
                    }
                    GridRow {
                        Text("Rejected / failed").foregroundStyle(.secondary)
                        Text("\(Formatting.count(snapshot.rejected)) / \(Formatting.count(snapshot.failed))")
                            .monospacedDigit()
                            .foregroundStyle(snapshot.rejected + snapshot.failed > 0 ? Theme.warning : .primary)
                    }
                    GridRow {
                        Text("Test Window").foregroundStyle(.secondary)
                        Text(model.isActive ? (snapshot.isTestWindowFocused ? "Focused" : "Not focused") : "n/a")
                            .foregroundStyle(model.isActive && !snapshot.isTestWindowFocused ? Theme.warning : .primary)
                    }
                    GridRow {
                        Text("Focus changes").foregroundStyle(.secondary)
                        Text(Formatting.count(model.isActive ? snapshot.focusChanges : report?.focusChanges ?? 0))
                            .monospacedDigit()
                    }
                    GridRow {
                        Text("Permission failures").foregroundStyle(.secondary)
                        let failures = model.isActive ? snapshot.permissionFailures : report?.permissionFailures ?? 0
                        Text(Formatting.count(failures))
                            .monospacedDigit()
                            .foregroundStyle(failures > 0 ? Theme.danger : .primary)
                    }
                }
                .font(.callout)
                if let reasons = report?.reasons, !reasons.isEmpty {
                    Text("Failures by reason").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    ForEach(DiagnosticRejectReason.allCases.filter { (reasons[$0] ?? 0) > 0 }, id: \.self) { reason in
                        HStack {
                            Text(reason.displayName)
                            Spacer()
                            Text(Formatting.count(reasons[reason] ?? 0)).monospacedDigit()
                        }
                        .font(.caption)
                    }
                }
            }
        }
        .frame(width: 340)
    }

    @ViewBuilder
    private func rateRow(_ title: String, _ value: Double, alert: Bool = false) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary)
            Text(String(format: "%.1f /s", value))
                .monospacedDigit()
                .foregroundStyle(alert ? Theme.danger : .primary)
        }
    }

    private func liveMonitor(_ model: DiagnosticsModel) -> some View {
        Card(title: "Event monitor", systemImage: "list.bullet.rectangle") {
            if model.liveFeed.isEmpty {
                Text("Generated and received events appear here as they happen.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 200)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        ForEach(model.liveFeed) { entry in
                            HStack(spacing: 8) {
                                Image(systemName: entry.direction == .generated ? "arrow.up.right" : "arrow.down.left")
                                    .foregroundStyle(entry.direction == .generated ? Theme.accent : Theme.success)
                                    .frame(width: 14)
                                Text(Formatting.eventTime(entry.timestamp)).monospacedDigit()
                                Label(entry.kind.displayName, systemImage: entry.kind.systemImage)
                                    .frame(width: 130, alignment: .leading)
                                Text(entry.sequence.map { "#\($0)" } ?? "-")
                                    .monospacedDigit()
                                    .frame(width: 60, alignment: .leading)
                                Text(entry.status)
                                    .foregroundStyle(entry.isProblem ? Theme.danger : .secondary)
                                Spacer(minLength: 0)
                            }
                            .font(.caption)
                        }
                    }
                }
                .frame(minHeight: 200, maxHeight: 260)
            }
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Session events

    private func sessionEventsCard(_ report: DiagnosticsReport) -> some View {
        Card(title: "Focus and permission events", systemImage: "exclamationmark.bubble") {
            if report.sessionEvents.isEmpty {
                Text("The Test Window kept focus and permission was never lost.")
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(report.sessionEvents) { event in
                        HStack(spacing: 10) {
                            Text(Formatting.eventTime(event.timestamp)).monospacedDigit()
                            Text(event.kind.displayName)
                                .foregroundStyle(event.kind.isPermissionFailure ? Theme.danger : Theme.warning)
                            if !event.detail.isEmpty {
                                Text(event.detail).foregroundStyle(.secondary)
                            }
                        }
                        .font(.callout)
                    }
                }
            }
        }
    }

    // MARK: - Comparison

    private func comparisonCard(_ rows: [DiagnosticSessionComparison]) -> some View {
        Card(title: "Session comparison", systemImage: "chart.bar.xaxis") {
            VStack(alignment: .leading, spacing: 16) {
                Grid(alignment: .trailing, horizontalSpacing: 18, verticalSpacing: 6) {
                    GridRow {
                        Text("Session").gridColumnAlignment(.leading)
                        Text("Generated"); Text("Dispatched"); Text("Delivered"); Text("Delivery")
                        Text("Mean latency"); Text("P95 latency"); Text("Dropped"); Text("Duplicates")
                        Text("Focus"); Text("Permission")
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    Divider()
                    ForEach(rows) { row in
                        GridRow {
                            Text(label(row))
                            Text(Formatting.count(row.generated))
                            Text(Formatting.count(row.dispatched))
                            Text(Formatting.count(row.delivered))
                            Text(Formatting.percent(row.deliveryRate)).foregroundStyle(deliveryTint(row.deliveryRate))
                            Text(Formatting.milliseconds(row.meanLatencyMs))
                            Text(Formatting.milliseconds(row.p95LatencyMs))
                            Text(Formatting.count(row.dropped))
                                .foregroundStyle(row.dropped > 0 ? Theme.warning : .primary)
                            Text(Formatting.count(row.duplicates))
                            Text(Formatting.count(row.focusChanges))
                            Text(Formatting.count(row.permissionFailures))
                        }
                        .monospacedDigit()
                    }
                }
                .font(.callout)
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 16), GridItem(.flexible(), spacing: 16),
                                    GridItem(.flexible(), spacing: 16)], spacing: 16) {
                    comparisonChart("Delivery rate (%)", rows) { ($0.deliveryRate ?? 0) * 100 }
                    Chart {
                        ForEach(rows) { row in
                            BarMark(x: .value("Session", label(row)), y: .value("ms", row.meanLatencyMs ?? 0))
                                .foregroundStyle(by: .value("Latency", "Mean"))
                                .position(by: .value("Latency", "Mean"))
                            BarMark(x: .value("Session", label(row)), y: .value("ms", row.p95LatencyMs ?? 0))
                                .foregroundStyle(by: .value("Latency", "P95"))
                                .position(by: .value("Latency", "P95"))
                        }
                    }
                    .chartForegroundStyleScale(["Mean": Theme.accent, "P95": Theme.warning])
                    .chartYAxisLabel("Latency (ms)")
                    .frame(height: 180)
                    comparisonChart("Dropped events", rows) { Double($0.dropped) }
                }
            }
        }
    }

    private func comparisonChart(_ title: String, _ rows: [DiagnosticSessionComparison],
                                 value: @escaping (DiagnosticSessionComparison) -> Double) -> some View {
        Chart(rows) { row in
            BarMark(x: .value("Session", label(row)), y: .value(title, value(row)))
                .foregroundStyle(Theme.accent)
        }
        .chartYAxisLabel(title)
        .frame(height: 180)
    }

    private func label(_ row: DiagnosticSessionComparison) -> String {
        Formatting.eventDateTime(row.session.startedAt)
    }

    // MARK: - History

    private func historyCard(_ model: DiagnosticsModel) -> some View {
        @Bindable var model = model
        return Card(title: "Session history", systemImage: "clock.arrow.circlepath") {
            if model.sessions.isEmpty {
                Text("No diagnostics sessions yet. Select two or more sessions (Command-click) to compare them.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 60)
            } else {
                VStack(alignment: .trailing, spacing: 8) {
                    Table(model.sessions, selection: $model.historySelection) {
                        TableColumn("Started") { summary in
                            Text(Formatting.eventDateTime(summary.session.startedAt)).monospacedDigit()
                        }
                        .width(min: 170)
                        TableColumn("Ended") { summary in
                            Text(summary.session.endedAt.map { Formatting.eventTime($0) } ?? "Running")
                                .monospacedDigit()
                        }
                        TableColumn("Duration") { summary in
                            Text(summary.session.duration.map { Formatting.shortDuration($0) } ?? "n/a")
                        }
                        TableColumn("Generated") { summary in Text(Formatting.count(summary.generated)) }
                        TableColumn("Received") { summary in Text(Formatting.count(summary.received)) }
                        TableColumn("Rejected / failed") { summary in
                            Text("\(Formatting.count(summary.rejected)) / \(Formatting.count(summary.failed))")
                        }
                        TableColumn("Delivery") { summary in Text(Formatting.percent(summary.deliveryRate)) }
                        TableColumn("Outcome") { summary in
                            Text(summary.session.outcome?.displayName ?? "Running")
                                .foregroundStyle(summary.session.outcome == .completed ? Theme.success : Theme.warning)
                        }
                    }
                    .frame(minHeight: 200)
                    HStack {
                        if model.historySelection.count > 1 {
                            Text("\(model.historySelection.count) sessions selected for comparison")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else if let selected = model.selectedSession {
                            Text("Selected: \(Formatting.eventDateTime(selected.session.startedAt))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Button("Delete Session", role: .destructive) { model.deleteSession(id: selected.id) }
                                .disabled(model.isActive && selected.id == model.snapshot.sessionID)
                        }
                        Spacer()
                        Button("Clear History", role: .destructive) { model.clearHistory() }
                            .disabled(model.isActive)
                    }
                }
            }
        }
    }
}

/// Live and per-session figures for one event type.
private struct KindTile: View {
    let kind: DiagnosticEventKind
    let generated: Int
    let received: Int
    let rate: Double?
    let stats: DiagnosticKindStats?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(kind.displayName, systemImage: kind.systemImage)
                .font(.headline)
            HStack(alignment: .firstTextBaseline) {
                Text(Formatting.count(received)).font(.title2.weight(.semibold)).monospacedDigit()
                Text("received").foregroundStyle(.secondary)
                Spacer()
                if let rate {
                    Text(String(format: "%.1f /s", rate)).monospacedDigit().foregroundStyle(Theme.accent)
                }
            }
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 3) {
                GridRow {
                    Text("Generated").foregroundStyle(.secondary)
                    Text(Formatting.count(generated)).monospacedDigit()
                }
                GridRow {
                    Text("Delivery").foregroundStyle(.secondary)
                    Text(Formatting.percent(stats?.deliveryRate)).monospacedDigit()
                }
                GridRow {
                    Text("Latency").foregroundStyle(.secondary)
                    Text("mean \(Formatting.milliseconds(stats?.meanLatencyMs)), "
                         + "p95 \(Formatting.milliseconds(stats?.p95LatencyMs))").monospacedDigit()
                }
                GridRow {
                    Text("Missing").foregroundStyle(.secondary)
                    Text(Formatting.count(stats?.missing ?? 0)).monospacedDigit()
                        .foregroundStyle((stats?.missing ?? 0) > 0 ? Theme.warning : .primary)
                }
            }
            .font(.caption)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.accent.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
    }
}

private struct LabeledSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let format: (Double) -> String

    var body: some View {
        HStack {
            Text(title).frame(width: 90, alignment: .leading)
            Slider(value: $value, in: range, step: step)
            Text(format(value))
                .monospacedDigit()
                .frame(width: 100, alignment: .trailing)
        }
    }
}

struct DiagnosticsPhasePill: View {
    let phase: DiagnosticsPhase

    var body: some View {
        let tint = phase == .idle ? Theme.secondaryText : phase == .settling ? Theme.warning : Theme.success
        Label(phase.label, systemImage: phase == .idle ? "circle" : "dot.radiowaves.left.and.right")
            .font(.callout.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(tint.opacity(0.14), in: Capsule())
    }
}

/// Shown above every screen while a diagnostics session runs.
struct DiagnosticsBanner: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let model = app.diagnostics
        HStack(spacing: 12) {
            Image(systemName: "waveform.path.ecg")
            Text("Diagnostics session running: \(Formatting.count(model.snapshot.generated)) generated, "
                 + "\(Formatting.count(model.receivedTotal)) received. Events go to the Test Window only.")
                .font(.callout)
            Spacer()
            Button("Stop") { model.stop() }
            EmergencyStopButton(compact: true)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Theme.accent.opacity(0.18))
    }
}
#endif
