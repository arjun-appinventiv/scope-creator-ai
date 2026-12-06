#if os(macOS)
import AppKit
import MotionLabCore
import MotionLabMac
import SwiftUI

/// The Diagnostics Lab's dedicated target. Diagnostics events are only ever sent here, and
/// everything it receives (synthetic or physical) is logged independently of what was generated.
struct TestWindowView: View {
    @Environment(AppModel.self) private var app
    let probe: TestWindowProbe

    var body: some View {
        let model = app.diagnostics
        VStack(spacing: 0) {
            header(model)
            Divider()
            HStack(spacing: 0) {
                EventCaptureArea(probe: probe) { model.receive($0) }
                    .overlay { captureOverlay(model) }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                recentEvents(model)
                    .frame(width: 260)
            }
        }
        .frame(minWidth: 760, minHeight: 520)
        .onAppear { NSEvent.isMouseCoalescingEnabled = false }
        .onDisappear {
            NSEvent.isMouseCoalescingEnabled = true
            probe.markClosed()
        }
        .alert("Diagnostics", isPresented: errorBinding(model)) {
            Button("OK", role: .cancel) { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    private func header(_ model: DiagnosticsModel) -> some View {
        HStack(spacing: 14) {
            DiagnosticsPhasePill(phase: model.snapshot.phase)
            ForEach(DiagnosticEventKind.allCases) { kind in
                VStack(alignment: .leading, spacing: 1) {
                    Label(kind.displayName, systemImage: kind.systemImage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(Formatting.count(model.receivedCounts[kind] ?? 0))
                        .font(.headline.monospacedDigit())
                }
            }
            Spacer()
            if model.isActive {
                Button("Stop") { model.stop() }
            } else {
                Button("Start") { Task { await model.start() } }
                    .disabled(model.startBlocker != nil)
                    .help(model.startBlocker ?? "Generate events into this window")
                Button("Reset") { model.resetCounters() }
                    .disabled(model.receivedTotal == 0)
            }
            EmergencyStopButton(compact: true)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func captureOverlay(_ model: DiagnosticsModel) -> some View {
        VStack(spacing: 6) {
            Image(systemName: "scope")
                .font(.system(size: 34, weight: .light))
            Text(model.isActive ? "Receiving events. Keep this window in front." : "Capture area")
                .font(.headline)
            Text("Mouse movement, clicks, scrolling and keys are recorded here. "
                 + "Events are stored only during a session.")
                .font(.caption)
                .multilineTextAlignment(.center)
            if let last = model.lastReceivedAt {
                Text("Last event \(Formatting.eventTime(last))")
                    .font(.caption.monospacedDigit())
            }
            Text("\(Formatting.count(model.receivedTotal)) received")
                .font(.title2.weight(.semibold).monospacedDigit())
                .padding(.top, 4)
        }
        .foregroundStyle(Theme.secondaryText)
        .padding(30)
        .allowsHitTesting(false)
    }

    private func recentEvents(_ model: DiagnosticsModel) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Received events")
                .font(.headline)
                .padding(12)
            Divider()
            if model.recentReceived.isEmpty {
                Text("Nothing received yet.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(model.recentReceived) { event in
                    HStack(spacing: 8) {
                        Image(systemName: event.kind.systemImage)
                            .foregroundStyle(event.source == .taggedSynthetic ? Theme.accent : Theme.warning)
                            .frame(width: 16)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(event.detail).lineLimit(1)
                            Text(event.sequence.map { "#\($0) · synthetic" } ?? "untagged input")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(Formatting.eventTime(event.timestamp))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .listStyle(.plain)
            }
        }
    }

    private func errorBinding(_ model: DiagnosticsModel) -> Binding<Bool> {
        Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })
    }
}

/// Hosts the AppKit view that receives raw events.
struct EventCaptureArea: NSViewRepresentable {
    let probe: TestWindowProbe
    let onEvent: @MainActor (CapturedEvent) -> Void

    func makeNSView(context: Context) -> EventCaptureNSView {
        let view = EventCaptureNSView()
        view.probe = probe
        view.onEvent = onEvent
        return view
    }

    func updateNSView(_ view: EventCaptureNSView, context: Context) {
        view.probe = probe
        view.onEvent = onEvent
    }

    static func dismantleNSView(_ view: EventCaptureNSView, coordinator: ()) {
        view.probe?.markClosed()
    }
}

/// Receives mouse movement, clicks, scrolling and keys, reads each event's tag, and keeps the
/// probe's geometry and focus state current.
final class EventCaptureNSView: NSView {
    var probe: TestWindowProbe?
    var onEvent: (@MainActor (CapturedEvent) -> Void)?
    private var trackingArea: NSTrackingArea?
    private var observers: [NSObjectProtocol] = []

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.white.withAlphaComponent(0.03).setFill()
        bounds.fill()
        NSColor.white.withAlphaComponent(0.12).setStroke()
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 12, dy: 12), xRadius: 12, yRadius: 12)
        path.setLineDash([6, 4], count: 2, phase: 0)
        path.lineWidth = 1.5
        path.stroke()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        guard let window else {
            probe?.markClosed()
            return
        }
        window.acceptsMouseMovedEvents = true
        window.makeFirstResponder(self)
        let center = NotificationCenter.default
        let windowNames: [Notification.Name] = [NSWindow.didMoveNotification, NSWindow.didResizeNotification,
                                                NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
                                                NSWindow.didChangeScreenNotification,
                                                NSWindow.didChangeOcclusionStateNotification]
        for name in windowNames {
            observers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.reportGeometry() }
            })
        }
        observers.append(center.addObserver(forName: NSWindow.willCloseNotification, object: window,
                                            queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.probe?.markClosed() }
        })
        for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.reportGeometry() }
            })
        }
        reportGeometry()
    }

    override func layout() {
        super.layout()
        reportGeometry()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    /// Converts the view's frame to global display coordinates (origin at the top-left of the
    /// primary display), the space Core Graphics events use.
    private func reportGeometry() {
        guard let window, let probe else { return }
        let inWindow = convert(bounds, to: nil)
        let onScreen = window.convertToScreen(inWindow)
        let primaryHeight = NSScreen.screens.first?.frame.height ?? onScreen.maxY
        let global = CGRect(x: onScreen.minX, y: primaryHeight - onScreen.maxY,
                            width: onScreen.width, height: onScreen.height)
        let active = window.isKeyWindow && NSApp.isActive && window.isVisible
            && window.occlusionState.contains(.visible)
        probe.update(captureArea: global.insetBy(dx: 16, dy: 16), isActive: active, windowNumber: window.windowNumber)
    }

    // MARK: - Events

    override func mouseMoved(with event: NSEvent) { capture(.mouseMove, event, detail: position(event)) }
    override func mouseDragged(with event: NSEvent) { capture(.mouseMove, event, detail: "Drag " + position(event)) }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        capture(.mouseClick, event, detail: "Left click " + position(event))
    }

    override func rightMouseDown(with event: NSEvent) {
        capture(.mouseClick, event, detail: "Right click " + position(event))
    }

    override func scrollWheel(with event: NSEvent) {
        capture(.scroll, event, detail: String(format: "Scroll %.1f, %.1f", event.scrollingDeltaX,
                                               event.scrollingDeltaY))
    }

    override func keyDown(with event: NSEvent) {
        // Shortcuts (⌘., ⌃⌥⌘.) are handled before this; plain keys are recorded and never typed anywhere.
        let characters = event.characters ?? ""
        capture(.keyboard, event, detail: characters.isEmpty ? "Key \(event.keyCode)" : "Key \"\(characters)\"")
    }

    private func position(_ event: NSEvent) -> String {
        let point = convert(event.locationInWindow, from: nil)
        return String(format: "(%.0f, %.0f)", point.x, point.y)
    }

    private func capture(_ kind: DiagnosticEventKind, _ event: NSEvent, detail: String) {
        // Receipt time is taken when the window handles the event, so latency covers delivery and dispatch.
        let tag = event.cgEvent?.getIntegerValueField(.eventSourceUserData) ?? 0
        onEvent?(CapturedEvent(kind: kind, timestamp: DiagnosticTime.now(), tag: tag, detail: detail))
    }
}
#endif
