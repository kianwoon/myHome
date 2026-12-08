import SwiftUI

/// The Voice tab: hold the mic to talk (or type), the agent answers on screen
/// and aloud. Needs the voice settings from the plist, which a signed-in app has.
struct VoiceView: View {
    let services: HomeServices

    var body: some View {
        if let voice = services.voice, let models = services.models {
            VoiceScreen(services: services, voice: voice, models: models)
        } else {
            ContentUnavailableView("voice.unavailable", systemImage: "mic.slash")
        }
    }
}

private struct VoiceScreen: View {
    @StateObject private var model: VoiceModel
    @ObservedObject var models: ModelSettingsStore
    @State private var typed = ""
    @State private var showSettings = false

    init(services: HomeServices, voice: VoiceConfig, models: ModelSettingsStore) {
        _model = StateObject(wrappedValue: VoiceModel(services: services, voice: voice))
        self.models = models
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                transcript
                if let issue = model.issue { IssueBanner(issue: issue, onModelSettings: { showSettings = true }) }
                composer
                micButton
            }
            .padding()
            .navigationTitle("voice.title")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !model.turns.isEmpty {
                        Button("voice.clear", systemImage: "trash") { model.clear() }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("voice.settings", systemImage: "gearshape") { showSettings = true }
                }
            }
            .sheet(isPresented: $showSettings) { ModelSettingsView(store: models, standalone: true) }
        }
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if model.turns.isEmpty {
                        Text("voice.hint").foregroundStyle(.secondary).frame(maxWidth: .infinity)
                            .multilineTextAlignment(.center).padding(.top, 40)
                    }
                    ForEach(model.turns) { VoiceTurnView(turn: $0).id($0.id) }
                    LiveTranscript(listener: model.listener)
                    if model.busy { ProgressView().frame(maxWidth: .infinity) }
                }
            }
            .onChange(of: model.turns.count) { _, _ in
                if let last = model.turns.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } }
            }
        }
    }

    private var composer: some View {
        HStack {
            TextField("voice.placeholder", text: $typed, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .submitLabel(.send)
                .onSubmit(sendTyped)
            Button("voice.send", systemImage: "paperplane.fill", action: sendTyped)
                .labelStyle(.iconOnly)
                .disabled(typed.trimmed.isEmpty || model.busy)
        }
    }

    private func sendTyped() {
        let text = typed
        typed = ""
        Task { await model.send(text) }
    }

    private var micButton: some View {
        MicButton(listener: model.listener, busy: model.busy, onPress: model.pressBegan, onRelease: model.pressEnded)
    }
}

/// Press and hold to listen, release to send.
private struct MicButton: View {
    @ObservedObject var listener: SpeechListener
    let busy: Bool
    let onPress: () -> Void
    let onRelease: () -> Void
    @State private var holding = false

    var body: some View {
        let active = listener.isListening || holding
        Image(systemName: active ? "waveform" : "mic.fill")
            .font(.system(size: 40))
            .foregroundStyle(.white)
            .frame(width: 96, height: 96)
            .background(active ? Color.red : Color.accentColor, in: Circle())
            .scaleEffect(active ? 1.1 : 1)
            .animation(.easeOut(duration: 0.15), value: active)
            .opacity(busy ? 0.4 : 1)
            .accessibilityLabel("voice.mic")
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    guard !holding else { return }
                    holding = true
                    onPress()
                }
                .onEnded { _ in
                    holding = false
                    onRelease()
                })
    }
}
