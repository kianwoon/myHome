import KEFControl
import SwiftUI

/// One KEF speaker: power, input, volume and mute, plus what the app knows
/// about it. Only confirmed state is shown; a write that does not confirm
/// leaves a note under the controls.
struct SpeakerPage: View {
    @ObservedObject var context: HomeContext
    let id: String
    @Environment(\.dismiss) private var dismiss
    @State private var preview: Double?
    @State private var dragging = false
    @State private var commitTask: Task<Void, Never>?
    @State private var refreshing = false
    @State private var confirmRemove = false
    @State private var renaming = false
    @State private var newName = ""

    private var model: SpeakerModel { context.speakers }
    private var state: KEFState? { model.state(id) }
    private var active: Bool { model.isOn(id) == true }
    private var writable: Bool { model.isReachable(id) }
    private var pending: Set<KEFPendingControl> { model.readings[id]?.pending ?? [] }
    private var ceiling: Double { Double(model.volumeCeiling(id)) }

    var body: some View {
        NavigationStack {
            Form {
                if let record = model.record(id) {
                    statusSection
                    controlsSection
                    infoSection(record)
                    actionsSection
                }
            }
            .glowForm()
            .navigationTitle(model.record(id)?.name ?? "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("accounts.done") { dismiss() }
                }
            }
            .confirmationDialog("speaker.remove.confirm", isPresented: $confirmRemove, titleVisibility: .visible) {
                Button("speaker.remove", role: .destructive) {
                    model.remove(id)
                    dismiss()
                }
            } message: { Text("speaker.remove.note") }
            .alert("speaker.rename", isPresented: $renaming) {
                TextField("speaker.rename.prompt", text: $newName)
                Button("speaker.rename.save") { model.update(id, name: newName) }
                Button("common.cancel", role: .cancel) {}
            }
        }
        .task { await model.refresh(id, manual: true) }
    }

    // MARK: Sections

    private var statusSection: some View {
        GlowSection {
            Toggle(isOn: Binding(get: { active },
                                 set: { value in Task { await model.setPower(id, value) } })) {
                HStack {
                    Text("speaker.power")
                    if pending.contains(.power) { ProgressView() }
                }
            }
            .disabled(!writable || pending.contains(.power))
            LabeledContent("speaker.state", value: stateText)
            if let problem = model.problem(id) {
                Label(problem, systemImage: "exclamationmark.circle").font(.footnote).foregroundStyle(Color.glow(.dangerText))
            }
        }
    }

    private var controlsSection: some View {
        GlowSection {
            Picker("speaker.input", selection: inputBinding) {
                if state?.input == nil { Text("speaker.input.none").tag("") }
                if let input = state?.input, !KEFInput.selectable.contains(input) {
                    Text(input.label).tag(input.wireValue)
                }
                ForEach(KEFInput.selectable, id: \.wireValue) { Text($0.label).tag($0.wireValue) }
            }
            .disabled(!writable || !active || pending.contains(.input))
            VStack(alignment: .leading) {
                HStack {
                    Text("speaker.volume")
                    Spacer()
                    Text(volumeText).monospacedDigit().foregroundStyle(.secondary)
                }
                Slider(value: Binding(get: { preview ?? Double(state?.volume ?? 0) },
                                      set: { value in
                                          preview = value
                                          // A drag commits once on release; a step without a drag
                                          // (VoiceOver, keyboard) commits after a short quiet period.
                                          guard !dragging else { return }
                                          scheduleCommit(after: model.config.commitDebounce)
                                      }),
                       in: Double(model.config.volumeRange.lowerBound)...max(ceiling, 1), step: 1,
                       onEditingChanged: { editing in
                           dragging = editing
                           if !editing { scheduleCommit(after: 0) }
                       })
                    .disabled(!writable || !active || state?.volume == nil)
                    .accessibilityLabel("speaker.volume")
            }
            HStack {
                Button { step(-model.config.volumeStep) } label: { Image(systemName: "minus") }
                    .accessibilityLabel("speaker.volume.down")
                Spacer()
                Button { Task { await model.write(id, .mute(!(state?.muted ?? false))) } } label: {
                    Label(state?.muted == true ? "speaker.unmute" : "speaker.mute",
                          systemImage: state?.muted == true ? "speaker.slash.fill" : "speaker.wave.2")
                }
                Spacer()
                Button { step(model.config.volumeStep) } label: { Image(systemName: "plus") }
                    .accessibilityLabel("speaker.volume.up")
            }
            .buttonStyle(.borderless)
            .disabled(!writable || !active)
        }
    }

    private func infoSection(_ record: KEFSpeakerRecord) -> some View {
        GlowSection {
            LabeledContent("speaker.model", value: record.identity.model)
            if !record.identity.firmware.isEmpty { LabeledContent("speaker.firmware", value: record.identity.firmware) }
            LabeledContent("speaker.address", value: record.address)
            if !record.room.isEmpty { LabeledContent("speaker.room", value: record.room) }
            if let last = model.readings[id]?.lastSuccess {
                LabeledContent("speaker.lastUpdate", value: last.formatted(date: .omitted, time: .standard))
            }
        }
    }

    private var actionsSection: some View {
        GlowSection {
            Button {
                refreshing = true
                Task {
                    await model.refresh(id, manual: true, userInitiated: true)
                    refreshing = false
                }
            } label: { Text(refreshing ? "speaker.refreshing" : "speaker.refresh") }
                .disabled(refreshing)
            Button("speaker.rename") {
                newName = model.record(id)?.name ?? ""
                renaming = true
            }
            Button("speaker.remove", role: .destructive) { confirmRemove = true }
                .foregroundStyle(Color.glow(.dangerText))
        }
    }

    // MARK: Helpers

    private var stateText: String {
        guard model.isReachable(id) else {
            return model.hasFailed(id) ? String(localized: "tile.offline") : String(localized: "tile.unknown")
        }
        switch model.isOn(id) {
        case true?: return String(localized: "tile.on")
        case false?: return String(localized: "speaker.standby")
        case nil: return String(localized: "tile.unknown")
        }
    }

    private var volumeText: String {
        guard let volume = state?.volume else { return String(localized: "speaker.volume.none") }
        return "\(Int((preview ?? Double(volume)).rounded()))%"
    }

    private var inputBinding: Binding<String> {
        Binding(get: { state?.input?.wireValue ?? "" },
                set: { value in
                    guard !value.isEmpty else { return }
                    Task { await model.write(id, .input(KEFInput(wireValue: value))) }
                })
    }

    /// Sends the previewed volume once `delay` passes without a newer change.
    private func scheduleCommit(after delay: TimeInterval) {
        commitTask?.cancel()
        commitTask = Task {
            if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
            guard !Task.isCancelled, let value = preview else { return }
            await model.write(id, .volume(Int(value.rounded())))
            preview = nil
        }
    }

    /// One tap of the volume buttons, clamped to the speaker's range.
    private func step(_ delta: Int) {
        let target = min(max((state?.volume ?? 0) + delta, model.config.volumeRange.lowerBound), model.volumeCeiling(id))
        Task { await model.write(id, .volume(target)) }
    }
}
