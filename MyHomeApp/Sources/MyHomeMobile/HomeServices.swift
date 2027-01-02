import Combine
import Foundation
import HomeAgent
import HomeSync
import TuyaCloud

/// The one bootstrap of the app's models, used by the UI (`RootView`) and by
/// the Siri intents alike: both sessions are restored from the Keychain exactly
/// once, with no UI, and everyone then shares the same models and Keychain
/// items. The cloud and agent code lives in the models; this only wires them.
@MainActor
final class HomeServices {
    static let shared = HomeServices()

    enum AgentFailure: Error {
        /// The config's voice or agent section is missing or invalid.
        case notConfigured
        /// The selected provider runs off the device and the user has not agreed to share with it
        /// (its display name). Nothing is sent until they do, in the model settings.
        case sharingNotAllowed(String)
    }

    let session: SessionModel
    let briturn: BriturnModel
    let speakers: SpeakerModel
    let casts: CastModel
    let context: HomeContext
    /// Translates datapoint names the schema ships in another language than the phone's, on device.
    let translator = DatapointNameTranslator()
    /// The user's scenes and the one gate scenes run through; shared by the UI and Siri.
    let scenes: SceneStore
    let sceneRuns: SceneRunModel
    /// Every device's own schedules, for the Scheduler.
    let schedules: MobileSchedules
    /// Keeps favorites, Keep on, rooms and scenes in step with the other device; nil without the plist keys.
    let sync: HomeSyncEngine?
    /// Nil when the plist has no usable settings (the config screen shows instead).
    let models: ModelSettingsStore?
    private let agentSettings: Result<HomeAgentSettings, AppConfig.Failure>
    private var bluetoothSync: AnyCancellable?
    private var restoring: Task<Void, Never>?
    private var loading: Task<Void, Never>?

    init() {
        let config = AppConfig.load()
        let store = KeychainStore()
        session = SessionModel(
            configResult: config, store: store,
            factory: { config, credentials in try TuyaCloudClient(config: config, credentials: credentials) })
        // One ledger and one instance of each synced store, shared by the UI, Siri and the sync engine.
        let ledger = SyncLedger()
        let lights = BriturnModel(configResult: AppConfig.loadBriturn(), settings: try? config.get().settings, ledger: ledger)
        briturn = lights
        speakers = SpeakerModel()
        casts = CastModel()
        let tuyaBLE = (try? config.get().settings)?.tuyaBLE.map { TuyaBLERoute(config: $0, store: store) }
        // Only the user's sign-out wipes the stored Bluetooth keys; a relaunch or an expired session keeps them.
        session.onSignOut = { tuyaBLE?.forgetStoredSecKeys() }
        let favorites = FavoritesStore(ledger: ledger)
        let keepOn = KeepOnStore(ledger: ledger)
        let assignments = RoomAssignments(ledger: ledger)
        context = HomeContext(session: session, briturn: briturn, speakers: speakers, casts: casts,
                              favorites: favorites, keepOn: keepOn, assignments: assignments, tuyaBLE: tuyaBLE,
                              translator: translator)
        let sceneStore = SceneStore(ledger: ledger)
        scenes = sceneStore
        // Sync is unavailable (and its settings row hidden) when the app's plist names no sync file.
        sync = SyncConfig(info: Bundle.main.infoDictionary).map {
            HomeSyncEngine(config: $0, ledger: ledger,
                           stores: HomeSyncStores(favorites: favorites, keepOn: keepOn, assignments: assignments, scenes: sceneStore,
                                                  briturn: lights))
        }
        context.sync = sync
        // Siri learns the scene names as phrase values.
        scenes.onNamesChanged = { MyHomeShortcuts.updateAppShortcutParameters() }
        sceneRuns = SceneRunModel(context: context)
        schedules = MobileSchedules(context: context)
        // Bluetooth listens only while Tuya is signed in, whichever screen is showing: driven by
        // the session itself, so a sign-out releases the links even after the tabs are gone.
        let sessionPhase = session.$phase
        bluetoothSync = tuyaBLE.map { route in
            sessionPhase.sink { phase in
                if case .signedIn = phase { route.setSignedIn(true) } else { route.setSignedIn(false) }
            }
        }
        agentSettings = AppConfig.loadAgent()
        if let settings = try? config.get().settings {
            models = ModelSettingsStore(voice: settings.voice, presets: (try? agentSettings.get().presets) ?? [])
        } else {
            models = nil
        }
    }

    /// Restores the Tuya session and the Briturn account from the Keychain.
    /// Single flight: every caller awaits the same restore.
    func ready() async {
        if restoring == nil {
            restoring = Task {
                async let tuya: Void = self.session.restore()
                async let lights: Void = self.briturn.start()
                _ = await (tuya, lights)
            }
        }
        await restoring?.value
    }

    /// `ready()`, then the device lists a request needs (the UI loads them
    /// itself as its tabs appear). The first call loads; later calls refresh
    /// unless `refresh` is false (a lookup that only needs names).
    func prepareForRequest(refresh: Bool = true) async {
        // Siri runs without the app coming to the front, where it would sync.
        if refresh { sync?.requestArrived() }
        await ready()
        if let loading = loading {
            await loading.value
            if refresh { await context.refresh() }
            return
        }
        let first = Task {
            await self.context.syncTuya(connected: self.isTuyaConnected)
            await self.briturn.settled()
            self.speakers.refreshDueInBackground()
            self.casts.refreshDueInBackground()
        }
        loading = first
        await first.value
    }

    var isTuyaConnected: Bool {
        if case .signedIn = session.phase { return true }
        return false
    }

    var voice: VoiceConfig? { session.settings?.voice }

    private var sharedVoice: VoiceModel?

    /// The one voice model (microphone, agent call, spoken reply, history), shared by the Voice
    /// screen and the iPad Home's voice card; nil without voice settings.
    func voiceModel() -> VoiceModel? {
        if sharedVoice == nil, let voice { sharedVoice = VoiceModel(services: self, voice: voice) }
        return sharedVoice
    }

    /// A runner for the selected model with the home tools; throws what the
    /// factory throws (Apple unavailable, missing key, ...) or `AgentFailure`.
    /// `conversationID` keeps one id across a conversation's requests (nil = a one-off request).
    func makeRunner(log: HomeActionLog? = nil, conversationID: String? = nil) throws -> HomeAgentRunner {
        guard let models = models, let voice = voice, let settings = try? agentSettings.get() else {
            throw AgentFailure.notConfigured
        }
        // Every path to the model (Voice screen, iPad card, Siri) comes through here, so nothing
        // leaves the device for a provider the user has not agreed to.
        let selected = models.config.selected
        if selected.needsSharingConsent { throw AgentFailure.sharingNotAllowed(selected.displayName) }
        return try AgentEngineFactory.makeRunner(
            config: models.config, settings: settings, tools: HomeAgentTools.make(context: context, voice: voice, log: log),
            keys: models.keys, session: .shared, conversationID: conversationID)
    }

    /// Earlier exchanges as the messages the runner takes, newest `limit` turns only.
    static func history(_ turns: [(request: String, reply: String)], limit: Int) -> [AgentMessage] {
        turns.suffix(max(limit, 0)).flatMap { [AgentMessage.user($0.request), AgentMessage.assistant($0.reply)] }
    }
}
