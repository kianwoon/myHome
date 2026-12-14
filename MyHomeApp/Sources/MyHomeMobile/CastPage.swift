import CastControl
import SwiftUI

/// One Google Cast speaker (Google Home / Nest Mini): volume, mute, what is
/// playing and transport, plus a Play menu (saved radio stations, a URL or a
/// YouTube search). A Cast speaker has no power switch. Only confirmed state is
/// shown; a write that does not confirm leaves a note under the controls.
struct CastPage: View {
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
    @State private var askingPlay = false
    @State private var playText = ""

    private var model: CastModel { context.casts }
    private var state: CastState? { model.state(id) }
    private var writable: Bool { model.isReachable(id) }
    private var playing: Bool { state?.appName != nil }
    private var range: ClosedRange<Int> { model.config.volumeRange }

    var body: some View {
        NavigationStack {
            Form {
                if let record = model.record(id) {
                    statusSection
                    volumeSection
                    playbackSection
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
            .alert("cast.play.title", isPresented: $askingPlay) {
                TextField("cast.play.prompt", text: $playText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("cast.play.go") { playTyped(playText) }
                Button("common.cancel", role: .cancel) {}
            } message: { Text("cast.play.note") }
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
            LabeledContent("speaker.state", value: stateText)
            if let problem = model.problem(id) {
                Label(problem, systemImage: "exclamationmark.circle").font(.footnote).foregroundStyle(Color.glow(.dangerText))
            }
        }
    }

    private var volumeSection: some View {
        GlowSection {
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
                       in: Double(range.lowerBound)...Double(range.upperBound), step: 1,
                       onEditingChanged: { editing in
                           dragging = editing
                           if !editing { scheduleCommit(after: 0) }
                       })
                    .disabled(!writable || state?.volume == nil)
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
            .disabled(!writable)
        }
    }

    private var playbackSection: some View {
        GlowSection {
            HStack {
                Menu {
                    ForEach(model.presets) { preset in
                        Button(preset.name) { Task { await model.play(id, preset: preset) } }
                    }
                    if !model.presets.isEmpty { Divider() }
                    Button("cast.play.url") { playText = ""; askingPlay = true }
                } label: { Label("cast.play", systemImage: "music.note") }
                    .disabled(!writable)
                Spacer()
                Group {
                    Button { Task { await model.write(id, .play) } } label: { Image(systemName: "play.fill") }
                        .accessibilityLabel("cast.resume")
                    Button { Task { await model.write(id, .pause) } } label: { Image(systemName: "pause.fill") }
                        .accessibilityLabel("cast.pause")
                    Button { Task { await model.write(id, .stop) } } label: { Image(systemName: "stop.fill") }
                        .accessibilityLabel("cast.stop")
                }
                .buttonStyle(.borderless)
                .disabled(!writable || !playing)
            }
        }
    }

    private func infoSection(_ record: CastSpeakerRecord) -> some View {
        GlowSection {
            if !record.model.isEmpty { LabeledContent("speaker.model", value: record.model) }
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
                    await model.refresh(id, manual: true)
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
        return state?.appName ?? String(localized: "cast.ready")
    }

    private var volumeText: String {
        guard let volume = state?.volume else { return String(localized: "speaker.volume.none") }
        return "\(Int((preview ?? Double(volume)).rounded()))%"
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
        let target = min(max((state?.volume ?? 0) + delta, range.lowerBound), range.upperBound)
        Task { await model.write(id, .volume(target)) }
    }

    /// An http(s) address plays as a stream; anything else is a YouTube search.
    private func playTyped(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        if let url = URL(string: trimmed), let host = url.host, CastMediaSource.from(url: url, title: "").isPlayable {
            Task { await model.write(id, .playMedia(CastMediaSource.from(url: url, title: host))) }
        } else {
            Task { await model.write(id, .playSearch(trimmed)) }
        }
    }
}
