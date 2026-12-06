#if os(macOS)
import MotionLabCore
import SwiftUI

struct ProfilesView: View {
    @Environment(AppModel.self) private var model
    @State private var editingID: UUID?
    @State private var pendingDelete: AutomationProfile?

    var body: some View {
        HSplitView {
            profileList
                .frame(minWidth: 220, idealWidth: 250, maxWidth: 320)
            Group {
                if let profile = model.profiles.first(where: { $0.id == editingID }) {
                    ProfileEditorView(profile: profile)
                        .id(profile.id)
                } else {
                    EmptyStateView(title: "No profile selected", systemImage: "slider.horizontal.3",
                                   message: "Select a profile to edit it, or create a new one.")
                }
            }
            .frame(minWidth: 480, maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear { editingID = editingID ?? model.selectedProfileID ?? model.profiles.first?.id }
        .confirmationDialog("Delete \"\(pendingDelete?.name ?? "")\"?", isPresented: deleteBinding,
                            titleVisibility: .visible) {
            Button("Delete Profile", role: .destructive) {
                if let profile = pendingDelete {
                    model.deleteProfile(id: profile.id)
                    editingID = model.profiles.first?.id
                }
                pendingDelete = nil
            }
            Button("Cancel", role: .cancel) { pendingDelete = nil }
        } message: {
            Text("Session history that used this profile is kept.")
        }
    }

    private var deleteBinding: Binding<Bool> {
        Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } })
    }

    private var profileList: some View {
        VStack(spacing: 0) {
            List(selection: $editingID) {
                Section("Profiles") {
                    ForEach(model.profiles) { profile in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(profile.name).lineLimit(1)
                                if profile.id == model.selectedProfileID {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(Theme.accent)
                                        .help("Active profile for automation")
                                }
                            }
                            Text(subtitle(for: profile))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        .padding(.vertical, 3)
                        .tag(profile.id)
                        .contextMenu {
                            Button("Use for Automation") { model.selectedProfileID = profile.id }
                            Button("Duplicate") { editingID = model.duplicateProfile(id: profile.id)?.id }
                            Divider()
                            Button("Delete…", role: .destructive) { pendingDelete = profile }
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            Divider()
            HStack(spacing: 4) {
                Button {
                    editingID = model.createProfile()?.id
                } label: {
                    Image(systemName: "plus")
                }
                .help("New profile")
                Button {
                    if let id = editingID { editingID = model.duplicateProfile(id: id)?.id }
                } label: {
                    Image(systemName: "plus.square.on.square")
                }
                .help("Duplicate profile")
                .disabled(editingID == nil)
                Button {
                    pendingDelete = model.profiles.first { $0.id == editingID }
                } label: {
                    Image(systemName: "minus")
                }
                .help("Delete profile")
                .disabled(editingID == nil || model.profiles.count <= 1)
                Spacer()
            }
            .buttonStyle(.borderless)
            .padding(8)
        }
    }

    private func subtitle(for profile: AutomationProfile) -> String {
        var parts: [String] = []
        if profile.mouse.isEnabled { parts.append(profile.mouse.pattern == .curved ? "Curved" : "Straight") }
        if profile.keyboard.isEnabled { parts.append("Keys") }
        parts.append("\(profile.schedule.sessionCount)× \(Formatting.shortDuration(profile.schedule.sessionDuration))")
        return parts.joined(separator: " · ")
    }
}

struct ProfileEditorView: View {
    @Environment(AppModel.self) private var model
    @State private var editor: ProfileEditorModel

    init(profile: AutomationProfile) {
        _editor = State(initialValue: ProfileEditorModel(profile: profile))
    }

    var body: some View {
        @Bindable var editor = editor
        VStack(spacing: 0) {
            Form {
                Section("General") {
                    TextField("Name", text: $editor.draft.name)
                    TextField("Notes", text: $editor.draft.notes, axis: .vertical)
                        .lineLimit(2...4)
                    if let target = editor.draft.preferredTarget {
                        LabeledContent("Preferred target") {
                            HStack {
                                Text(target.name)
                                Button("Forget") { editor.draft.preferredTarget = nil }
                                    .buttonStyle(.link)
                            }
                        }
                    }
                }

                Section {
                    Toggle("Move the pointer", isOn: $editor.draft.mouse.isEnabled)
                    Picker("Pattern", selection: $editor.draft.mouse.pattern) {
                        ForEach(MovementPattern.allCases) { pattern in
                            Text(pattern.displayName).tag(pattern)
                        }
                    }
                    .pickerStyle(.segmented)
                    .disabled(!editor.draft.mouse.isEnabled)
                    SliderRow(title: "Movement duration", value: $editor.draft.mouse.movementDuration,
                              range: 0.1...5, step: 0.1, unit: "s")
                        .disabled(!editor.draft.mouse.isEnabled)
                    SliderRow(title: "Pause between movements", value: $editor.draft.mouse.interval,
                              range: 0.2...30, step: 0.1, unit: "s")
                        .disabled(!editor.draft.mouse.isEnabled)
                    SliderRow(title: "Distance from window edge", value: $editor.draft.mouse.edgeInset,
                              range: 0...200, step: 5, unit: "pt")
                        .disabled(!editor.draft.mouse.isEnabled)
                } header: {
                    Text("Mouse")
                } footer: {
                    Text("About \(Int(editor.draft.mouse.movementsPerMinute.rounded())) movements per minute, confined to the target's front window.")
                }

                Section {
                    Toggle("Type test keystrokes", isOn: $editor.draft.keyboard.isEnabled)
                    TextField("Test text", text: $editor.draft.keyboard.testText, axis: .vertical)
                        .lineLimit(2...5)
                        .font(.body.monospaced())
                        .disabled(!editor.draft.keyboard.isEnabled)
                    SliderRow(title: "Interval between keystrokes", value: $editor.draft.keyboard.interval,
                              range: 0.05...5, step: 0.05, unit: "s")
                        .disabled(!editor.draft.keyboard.isEnabled)
                    Toggle("Only type into text fields", isOn: $editor.draft.keyboard.requireTextInputFocus)
                        .disabled(!editor.draft.keyboard.isEnabled)
                    Toggle("Allow Return and Tab keys", isOn: $editor.draft.keyboard.allowReturnAndTab)
                        .disabled(!editor.draft.keyboard.isEnabled)
                } header: {
                    Text("Keyboard")
                } footer: {
                    Text("Keystrokes go only to the target process. They are withheld when a password field has focus, when Secure Input is on, or when focus is elsewhere. Return and Tab are skipped unless allowed, so tests never submit forms by accident.")
                }

                Section {
                    SliderRow(title: "Session duration", value: $editor.draft.schedule.sessionDuration,
                              range: 5...3600, step: 5, unit: "s", formatter: Formatting.shortDuration)
                    Stepper(value: $editor.draft.schedule.sessionCount, in: ScheduleSettings.sessionCountRange) {
                        LabeledContent("Sessions", value: "\(editor.draft.schedule.sessionCount)")
                    }
                    SliderRow(title: "Pause between sessions", value: $editor.draft.schedule.pauseBetweenSessions,
                              range: 0...1800, step: 5, unit: "s", formatter: Formatting.shortDuration)
                        .disabled(editor.draft.schedule.sessionCount < 2)
                } header: {
                    Text("Schedule")
                } footer: {
                    Text("Planned run length: \(Formatting.shortDuration(editor.draft.schedule.plannedTotalDuration)). Runs always end on their own; MotionLab never repeats indefinitely.")
                }
            }
            .formStyle(.grouped)

            Divider()
            HStack {
                if let issue = editor.issues.first {
                    Label(issue, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.warning)
                        .font(.callout)
                } else if editor.isDirty {
                    Text("Unsaved changes").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Use for Automation") {
                    model.selectedProfileID = editor.original.id
                }
                .disabled(model.selectedProfileID == editor.original.id || model.isAutomationActive)
                Button("Revert") { editor.revert() }
                    .disabled(!editor.isDirty)
                Button("Save") { editor.save(using: model) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(!editor.canSave)
            }
            .padding(14)
        }
    }
}

struct SliderRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let unit: String
    var formatter: ((Double) -> String)?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text(formatter?(value) ?? "\(value.formatted(.number.precision(.fractionLength(0...2)))) \(unit)")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Slider(value: $value, in: range, step: step)
        }
    }
}
#endif
