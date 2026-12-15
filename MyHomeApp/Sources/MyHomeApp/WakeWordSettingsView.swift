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
                    SettingsSliderRow(title: "Sensitivity", value: $boost, range: AppSettings.wakeWordBoostRange,
                                      valueText: "", minLabel: "Strict", maxLabel: "Eager") { editing in
                        if !editing { wake.reload() }
                    }
                    SettingsFootnote("Move it toward Eager if MyHome misses you; toward Strict if it wakes by mistake.")
                }
            }
        } header: {
            Text("Wake word")
        } footer: {
            SettingsFootnote("Say the wake phrase, wait for the chime, then your command. Runs fully offline; the microphone stays on (orange dot) while armed and is released while MyHome listens to a command or speaks. Off by default.")
        }
    }

    @ViewBuilder private var phraseRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            SettingsFieldRow("Wake phrase") {
                HStack {
                    TextField("Wake phrase", text: $draft, prompt: Text(AppSettings.defaultWakeWordPhrase.capitalized))
                        .onSubmit(savePhrase)
                    Button("Save", action: savePhrase)
                        .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty || draft == wake.phrase)
                    Button("Reset") { draft = AppSettings.defaultWakeWordPhrase; savePhrase() }
                        .disabled(wake.phrase == AppSettings.defaultWakeWordPhrase)
                }
            }
            if let phraseProblem {
                SettingsResultMessage(.failure(phraseProblem))
            } else {
                SettingsFootnote("English words, Chinese characters, or pinyin for a character with several readings (hēi / hei1). Two to four words work best; very short phrases wake by mistake more often.")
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
            SettingsResultMessage(.working("Starting…"))
        case .armed:
            SettingsResultMessage(.success("Listening for the wake phrase"))
        case .paused:
            SettingsResultMessage(.info("Paused while MyHome is busy"))
        case .installing:
            SettingsResultMessage(.working("Downloading the wake-word model (~\(WakeWordModelSpec.approxDownloadMB) MB)…"))
        case .needsModel:
            HStack {
                SettingsResultMessage(.warning("The wake-word model is not installed."))
                Spacer()
                Button("Install (~\(WakeWordModelSpec.approxDownloadMB) MB)") { wake.installModelNow() }
            }
        case .unavailable(let reason):
            HStack {
                SettingsResultMessage(.failure(reason))
                Spacer()
                Button("Retry") { wake.retry() }
            }
        }
    }
}
