// Settings tabs behind AppSettings: Voice, Speech, Hotkey and Assistant
// (safety), plus the Cloud LLM fields used by the AI Models tab
// (AIModelsSettingsView). The tabs are assembled in SettingsView.
import MyHomeCore
import SwiftUI

/// Voice tab: spoken replies, voice language and the listening (VAD) knobs.
struct VoiceSettingsView: View {
    @AppStorage(AppSettings.spokenRepliesKey) private var spokenReplies = AppSettings.defaultSpokenReplies
    @AppStorage(AppSettings.voiceLocaleKey) private var voiceLocale = ""

    private let services: AppServices

    init(services: AppServices) {
        self.services = services
    }

    var body: some View {
        Form {
            Section {
                Toggle("Speak replies", isOn: $spokenReplies)
                TextField("Voice language", text: $voiceLocale, prompt: Text("System default"))
            } header: {
                Text("Voice")
            } footer: {
                SettingsFootnote("Voice language is a locale code such as en-GB; leave it empty to follow the system. " + voiceNote)
            }

            SpeechListeningSettingsSection()
        }
        .formStyle(.grouped)
        .padding(.top, 4)
    }

    private var voiceNote: String {
        if !SpeechCommandRecognizer.usageDescriptionsPresent(in: .main) {
            return "Voice input needs the Xcode-built app bundle (microphone usage description). Typed commands work everywhere."
        }
        return services.speech.isSupported
            ? "Push to talk from the command bar (⇧⌘M). Recognition runs offline on this Mac."
            : "No offline speech model is ready — install one on the Speech tab."
    }
}

/// Speech tab: engine choice and offline model install state.
struct SpeechSettingsView: View {
    private let services: AppServices

    init(services: AppServices) {
        self.services = services
    }

    var body: some View {
        Form {
            SpeechEngineSettingsSection(speech: services.speech)
        }
        .formStyle(.grouped)
        .padding(.top, 4)
    }
}

/// Hotkey tab: hold-to-talk shortcut, the wake word and the while-listening output mute.
struct HotkeySettingsView: View {
    private let services: AppServices

    init(services: AppServices) {
        self.services = services
    }

    var body: some View {
        Form {
            HotkeySettingsSection(hotkey: services.hotkey)
            WakeWordSettingsSection(wake: services.wake)
            OutputMuteSettingsSection(gate: services.outputGate)
        }
        .formStyle(.grouped)
        .padding(.top, 4)
    }
}

/// Cloud planner (Anthropic / OpenAI-compatible) fields for one provider.
struct CloudPlannerFields: View {
    @AppStorage(AppSettings.anthropicBaseURLKey) private var anthropicURL = ""
    @AppStorage(AppSettings.openAIBaseURLKey) private var openAIURL = ""
    @AppStorage(AppSettings.anthropicModelKey) private var anthropicModel = ""
    @AppStorage(AppSettings.openAIModelKey) private var openAIModel = ""
    @AppStorage(AppSettings.plannerTimeoutKey) private var plannerTimeout = AppSettings.defaultPlannerTimeout
    @AppStorage(AppSettings.plannerMaxTokensKey) private var maxTokens = AppSettings.defaultPlannerMaxTokens
    @AppStorage(AppSettings.cloudCatalogueBudgetKey) private var catalogueBudget = AppSettings.defaultCloudCatalogueBudget
    @AppStorage(AppSettings.cloudMaxDevicesKey) private var cloudMaxDevices = AppSettings.defaultCloudMaxDevices
    @AppStorage(AppSettings.plannerInstructionsKey) private var housekeeperInstructions = ""
    @StateObject private var keyEntry: SecretKeyEntryModel

    private let services: AppServices
    private let provider: AppSettings.PlannerProvider

    init(services: AppServices, provider: AppSettings.PlannerProvider) {
        self.services = services
        self.provider = provider
        _keyEntry = StateObject(wrappedValue: SecretKeyEntryModel(account: AppSettings.plannerSecretAccount(for: provider),
                                                                  secrets: services.secrets))
    }

    var body: some View {
        TextField("Base URL", text: baseURL, prompt: Text(defaultBaseURL))
        TextField("Model", text: model, prompt: Text(modelPlaceholder))
        SecretKeyEntryView(model: keyEntry, placeholder: keyEntry.hasStoredKey ? "Saved in Keychain (paste to replace)" : "Paste key")
        SettingsValueStepper("Request timeout", valueText: String(format: "%.0fs", plannerTimeout), value: $plannerTimeout, range: AppSettings.plannerTimeoutRange, step: 1)
        SettingsValueStepper("Max tokens", valueText: "\(maxTokens)", value: $maxTokens, range: AppSettings.plannerMaxTokensRange, step: 1024)
        SettingsValueStepper("Catalogue budget", valueText: "\(catalogueBudget) chars", value: $catalogueBudget, range: AppSettings.cloudCatalogueBudgetRange, step: 5000)
        SettingsValueStepper("Max devices", valueText: "\(cloudMaxDevices)", value: $cloudMaxDevices, range: AppSettings.cloudMaxDevicesRange, step: 10)
        SettingsFootnote("No context worries: the model has a large window; these only bound cost and latency.")
        VStack(alignment: .leading, spacing: 4) {
            Text("Housekeeper instructions")
            TextEditor(text: $housekeeperInstructions)
                .font(.caption.monospaced())
                .frame(minHeight: 90)
                .overlay(alignment: .topLeading) {
                    if housekeeperInstructions.isEmpty {
                        Text(AppSettings.housekeeperEnabled() ? PlannerPersona.agent : CloudPlanner.defaultInstructions)
                            .font(.caption.monospaced())
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 5).padding(.vertical, 8)
                            .allowsHitTesting(false)
                    }
                }
            HStack {
                SettingsFootnote(housekeeperInstructions.isEmpty ? "Using the default housekeeper." : "Custom instructions in use.")
                Spacer()
                Button("Reset to default") { housekeeperInstructions = "" }
                    .disabled(housekeeperInstructions.isEmpty)
            }
        }
        SecretKeyTestRow(model: keyEntry) { [services] in
            await CloudPlanner(controller: services.controller, secrets: services.secrets).testConnection()
        }
        .onAppear { keyEntry.onStoredKeyChange = { [services] in services.reloadPlanner() } }
    }

    private var defaultBaseURL: String {
        provider == .anthropic ? AppSettings.defaultAnthropicBaseURL : AppSettings.defaultOpenAIBaseURL
    }

    private var modelPlaceholder: String {
        provider == .anthropic ? AppSettings.anthropicModelPlaceholder : AppSettings.openAIModelPlaceholder
    }

    private var baseURL: Binding<String> { provider == .anthropic ? $anthropicURL : $openAIURL }
    private var model: Binding<String> { provider == .anthropic ? $anthropicModel : $openAIModel }
}

/// Assistant tab: safety settings for executed commands.
struct AssistantSettingsView: View {
    @AppStorage(AppSettings.confirmDeviceCountKey) private var confirmCount = AppSettings.defaultConfirmDeviceCount
    @AppStorage(AppSettings.commandVerifyTimeoutKey) private var verifyTimeout = AppSettings.defaultCommandVerifyTimeout
    @AppStorage(AppSettings.assistantCommandTimeoutKey) private var commandTimeout = AppSettings.defaultAssistantCommandTimeout
    @AppStorage(AppSettings.controlRetryMaxKey) private var retryMax = AppSettings.defaultControlRetryMax
    @AppStorage(AppSettings.controlParallelDevicesKey) private var parallelDevices = AppSettings.defaultControlParallelDevices

    private let services: AppServices

    init(services: AppServices) {
        self.services = services
    }

    var body: some View {
        Form {
            Section {
                SettingsValueStepper("Ask before changing", valueText: "\(confirmCount) or more devices", value: $confirmCount, range: AppSettings.confirmDeviceCountRange)
                SettingsValueStepper("Wait for a device to confirm a change", valueText: String(format: "%.1fs", verifyTimeout),
                                     value: $verifyTimeout, range: AppSettings.commandVerifyTimeoutRange, step: 0.5)
                SettingsValueStepper("Retry a device that did not answer", valueText: "\(retryMax) time\(retryMax == 1 ? "" : "s")",
                                     value: $retryMax, range: AppSettings.controlRetryMaxRange)
                SettingsValueStepper("Devices changed at the same time", valueText: "up to \(parallelDevices)",
                                     value: $parallelDevices, range: AppSettings.controlParallelDevicesRange)
            } header: {
                Text("Safety")
            } footer: {
                SettingsFootnote("Housekeeper requests follow the housekeeper's own confirmation policy (Settings → AI Models). Changes apply to the next command; the controller re-reads these settings when a command starts.")
            }
        }
        .formStyle(.grouped)
        .padding(.top, 4)
        .onChange(of: confirmCount) { _ in services.controller.config = .fromDefaults() }
        .onChange(of: verifyTimeout) { _ in services.controller.config = .fromDefaults() }
        .onChange(of: retryMax) { _ in services.controller.config = .fromDefaults() }
        .onChange(of: parallelDevices) { _ in services.controller.config = .fromDefaults() }
    }
}
