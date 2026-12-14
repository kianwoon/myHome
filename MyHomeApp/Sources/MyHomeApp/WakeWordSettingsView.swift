// Settings → Hotkey → "Wake word": opt-in always-on listening for the wake
// phrase, the one-time model install, live state and sensitivity.
import MyHomeCore
import SwiftUI

struct WakeWordSettingsSection: View {
    @ObservedObject var wake: WakeWordListener
    /// Boost, not threshold: replaying real misses showed the threshold has
    /// no effect on recall while boost decides it (see WakeWordSettings).
    @AppStorage(AppSettings.wakeWordBoostKey) private var boost = AppSettings.defaultWakeWordBoost
    @State private var draft = ""
    @State private var phraseProblem: String?

    var body: some View {
        Section {
            Toggle("Listen for \u{201C}\(wake.phrase.capitalized)\u{201D}", isOn: Binding(
                get: { wake.enabled },
                set: { wake.setEnabled($0) }))
            if wake.enabled {
                stateRow
                phraseRow
                VStack(alignment: .leading) {
                    Slider(value: $boost, in: AppSettings.wakeWordBoostRange) {
                        Text("Sensitivity")
                    } minimumValueLabel: {
                        Text("Strict").font(.caption)
                    } maximumValueLabel: {
                        Text("Eager").font(.caption)
                    } onEditingChanged: { editing in
                        if !editing { wake.reload() }
                    }
                    Text("Move it toward Eager if MyHome misses you; toward Strict if it wakes by mistake.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Wake word")
        } footer: {
            Text("Say the wake phrase, wait for the chime, then your command. Runs fully offline; the microphone stays on (orange dot) while armed and is released while MyHome listens to a command or speaks. Off by default.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var phraseRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                TextField("Wake phrase", text: $draft, prompt: Text(AppSettings.defaultWakeWordPhrase.capitalized))
                    .onSubmit(savePhrase)
                Button("Save", action: savePhrase)
                    .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty || draft == wake.phrase)
                Button("Reset") { draft = AppSettings.defaultWakeWordPhrase; savePhrase() }
                    .disabled(wake.phrase == AppSettings.defaultWakeWordPhrase)
            }
            if let phraseProblem {
                Label(phraseProblem, systemImage: "xmark.octagon").font(.caption).foregroundStyle(.red)
            } else {
                Text("English words, Chinese characters, or pinyin for a character with several readings (hēi / hei1). Two to four words work best; very short phrases wake by mistake more often.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .onAppear { draft = wake.phrase }
    }

    private func savePhrase() {
        phraseProblem = wake.setPhrase(draft)
        if phraseProblem == nil { draft = wake.phrase }
    }

    @ViewBuilder private var stateRow: some View {
        switch wake.state {
        case .off, .loading:
            Label("Starting…", systemImage: "hourglass").font(.caption)
        case .armed:
            Label("Listening for the wake phrase", systemImage: "ear").font(.caption).foregroundStyle(.green)
        case .paused:
            Label("Paused while MyHome is busy", systemImage: "pause.circle").font(.caption).foregroundStyle(.secondary)
        case .installing:
            Label("Downloading the wake-word model (~\(WakeWordModelSpec.approxDownloadMB) MB)…", systemImage: "arrow.down.circle").font(.caption)
        case .needsModel:
            HStack {
                Label("The wake-word model is not installed.", systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                Spacer()
                Button("Install (~\(WakeWordModelSpec.approxDownloadMB) MB)") { wake.installModelNow() }
            }
        case .unavailable(let reason):
            HStack {
                Label(reason, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.red)
                Spacer()
                Button("Retry") { wake.retry() }
            }
        }
    }
}
