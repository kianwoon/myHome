// Orchestrates one conversation turn: text/voice in → Level-1 grammar →
// the housekeeper agent (Cloud LLM with tools; see +Housekeeper) or, without
// one, the Level-2 planner / Jev → DeviceController → reply. Owns the pending
// confirmation so "yes"/"no" can finish a multi-device or ambiguous request.
// Everything that touches a device still goes through DeviceController.
import Combine
import Foundation

public struct AssistantReply: Equatable {
    public enum Kind: Equatable {
        case executed, needsConfirmation, ambiguous, status, planned, info, error
        /// The household closed the exchange: nothing to say or show.
        case dismissed
    }

    public let kind: Kind
    public let text: String
    public let result: CommandResult?
    /// How the reply was produced: "grammar" (Level 1), "model" (Level 2) or "jev" (Jev decider).
    public let source: String
    /// A reply that already has its own short spoken form (a scene's outcome);
    /// nil = SpokenPhrasing derives it from `result` / `text`.
    public let spoken: String?

    public init(kind: Kind, text: String, result: CommandResult? = nil, source: String, spoken: String? = nil) {
        self.kind = kind
        self.text = text
        self.result = result
        self.source = source
        self.spoken = spoken
    }
}

@MainActor
public final class AssistantCoordinator: ObservableObject {
    public static let grammarSource = "grammar"
    public static let modelSource = "model"
    /// Replies produced by the Jev decider (a choice classifier).
    public static let jevSource = "jev"
    /// Replies produced by the housekeeper agent (Cloud LLM with tools).
    public static let housekeeperSource = "housekeeper"
    /// Lead-in when Jev could not settle a request and the user is asked.
    public static let jevUnsureLead = "Jev wasn't sure"
    /// Reply when a voice session ended with no recognised words.
    public static let nothingHeardText = "I didn't hear anything."

    public let controller: DeviceController
    public let parser: VoiceCommandParser
    public var planner: NaturalLanguagePlanner?
    /// Set when Settings → AI Models enables Jev (router & matcher). It only
    /// ADVISES: an accepted match is always confirmed before it runs.
    public var jevDecider: JevCommandDecider?
    /// Set when a Cloud LLM is configured and the housekeeper is enabled: it
    /// then handles everything but confirm/cancel and the parser fast path.
    public var housekeeper: HousekeeperAgent? {
        didSet { housekeeper?.tools.sceneAssistant = sceneAssistant }
    }
    /// The user's scenes; an utterance that IS a scene name/phrase runs it (see +Scenes).
    public var scenes: SceneStore? {
        didSet { sceneAssistant.store = scenes }
    }
    /// Staged scene changes, the last action set and its passive offer (see +Scenes).
    public let sceneAssistant: SceneAssistant
    private var sceneObservation: AnyCancellable?
    /// "Save as scene…": the last multi-device action set, offered passively. Never a question:
    /// it is not part of `hasOpenQuestion`, so the next utterance is handled as usual.
    public var sceneOffer: SceneOffer? { sceneAssistant.offer }
    /// Parsed single-device commands / state questions run without the model.
    public var housekeeperFastPath = AppSettings.housekeeperFastPath()
    public var timeouts: AssistantTimeouts
    /// State questions name at most this many devices (AppSettings.stateQueryListMax).
    public var stateQueryListMax = AppSettings.stateQueryListMax()
    /// Diagnostics: every reply, with the housekeeper's trace when it produced it.
    public var replySink: ((AssistantReply, String, CommandOrigin, AgentTrace?) -> Void)?
    private var activeTask: Task<AssistantReply, Never>?

    @Published public private(set) var replies: [AssistantReply] = []
    @Published public private(set) var isBusy = false
    /// Requests waiting for "yes" (one per planned step).
    @Published public internal(set) var pending: [CommandRequest] = []
    /// Devices the user must pick between after an ambiguous request.
    @Published public internal(set) var pendingChoice: (command: DeviceCommand, candidates: [DeviceSummary])?

    public init(controller: DeviceController, parser: VoiceCommandParser = VoiceCommandParser(), planner: NaturalLanguagePlanner? = nil,
                timeouts: AssistantTimeouts = AssistantTimeouts()) {
        self.timeouts = timeouts
        self.controller = controller
        self.parser = parser
        self.planner = planner
        sceneAssistant = SceneAssistant(controller: controller, parser: parser)
        // The offer and the staged change are published by the scene assistant; views observe the coordinator.
        sceneObservation = sceneAssistant.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    }

    public var hasPendingConfirmation: Bool { !pending.isEmpty || sceneAssistant.hasPending }

    // MARK: - Entry points

    /// Handles one utterance from any interaction layer and returns the reply.
    @discardableResult
    public func handle(_ utterance: String, origin: CommandOrigin) async -> AssistantReply {
        isBusy = true
        defer { isBusy = false; activeTask = nil }
        controller.sync?.requestArrived()
        let task = Task { await process(utterance, origin: origin) }
        activeTask = task
        let reply = await task.value
        // A dismissal leaves no row behind (there is nothing to show).
        if reply.kind != .dismissed { replies.append(reply) }
        AppLog.assistant.info("reply kind=\(String(describing: reply.kind), privacy: .public) source=\(reply.source, privacy: .public) text=\(reply.text, privacy: .public)")
        if reply.kind == .error {
            // Local os_log only: pairs what was heard with the failure, to see which names an accent breaks.
            AppLog.assistant.info("unresolved heard=\(utterance, privacy: .private) origin=\(String(describing: origin), privacy: .public) error=\(reply.text, privacy: .public)")
        }
        replySink?(reply, utterance, origin, reply.source == Self.housekeeperSource ? housekeeper?.lastTrace : nil)
        return reply
    }

    /// Abandons the request in flight (the command bar's Cancel). The device
    /// write itself may still complete; only the wait is dropped.
    public func cancelActive() {
        activeTask?.cancel()
    }

    /// Runs every pending request (the user said yes).
    @discardableResult
    public func confirmPending() async -> AssistantReply? {
        controller.sync?.requestArrived()
        // A housekeeper plan runs through the agent's apply path (fan power-first, undo).
        if hasPendingConfirmation, let agent = housekeeper, agent.tools.hasPendingConfirmation {
            let reply = await runHousekeeperConfirmed(agent)
            replies.append(reply)
            return reply
        }
        guard let reply = await runPending() else { return nil }
        replies.append(reply)
        return reply
    }

    @discardableResult
    public func cancelPending() -> AssistantReply {
        housekeeper?.tools.clearPendingConfirmation()
        let reply = dropPending()
        replies.append(reply)
        return reply
    }

    /// Anything still waiting on the user: a plan, a device choice or the
    /// housekeeper's question.
    public var hasOpenQuestion: Bool {
        hasPendingConfirmation || pendingChoice != nil || housekeeper?.hasPendingQuestion == true
    }

    /// The user dismissed the session ("never mind", "算了") while a question
    /// was open: drop it silently, so a later "yes" can't run a stale plan.
    public func withdrawOpenQuestion() {
        guard hasOpenQuestion else { return }
        AppLog.assistant.info("open question withdrawn by a voice dismissal")
        housekeeper?.tools.clearPendingConfirmation()
        housekeeper?.clearPendingQuestion()
        pending = []
        pendingChoice = nil
        sceneAssistant.clearPending()
    }

    /// The user picked one of the ambiguous candidates.
    @discardableResult
    public func choose(deviceID: String, origin: CommandOrigin) async -> AssistantReply? {
        guard let choice = pendingChoice, let device = controller.device(id: deviceID) else { return nil }
        let reply = await runChoice(choice.command, device: device, origin: origin)
        replies.append(reply)
        return reply
    }

    /// A voice session ended without any recognised words: say so (it is
    /// not the same failure as words that match no command).
    @discardableResult
    public func noteNothingHeard() -> AssistantReply {
        AppLog.assistant.info("voice session ended with an empty transcript")
        let reply = AssistantReply(kind: .info, text: Self.nothingHeardText, source: Self.grammarSource)
        replies.append(reply)
        return reply
    }

    public func clearHistory() {
        replies = []
    }

    // MARK: - Processing

    func runPending() async -> AssistantReply? {
        // A staged scene change (save / delete / model-chosen run) waits for the same "yes".
        if let reply = await runPendingScene() { return reply }
        guard !pending.isEmpty else { return nil }
        let requests = pending
        pending = []
        sceneAssistant.beginActionSet()
        var results: [CommandResult] = []
        var timedOut = false
        for var request in requests {
            request.confirmed = true   // the user just said yes
            // Outcomes are kept as they arrive: a slow request costs only its
            // own devices ("took too long") and later ones are "not attempted",
            // never the whole confirmed set.
            if timedOut {
                results.append(Self.uncertainResult(request, controller: controller, reason: Self.notAttemptedText))
                continue
            }
            if let result = await boundedPerform(request) {
                results.append(result)
                recordForScene(result)
            } else {
                if Task.isCancelled { return timeoutReply() }
                timedOut = true
                results.append(Self.uncertainResult(request, controller: controller, reason: Self.tookTooLongText))
            }
        }
        let text = results.map(\.spokenSummary).joined(separator: " ")
        let anySent = results.contains { $0.outcomes.contains { $0.status.wasSent } }
        return AssistantReply(kind: anySent ? .executed : .error, text: text, result: results.last, source: Self.grammarSource)
    }

    // allow-hardcode: spoken UI copy.
    static let notAttemptedText = "not attempted (an earlier step took too long)"
    static let tookTooLongText = "took too long; the device may still apply it"

    static func uncertainResult(_ request: CommandRequest, controller: DeviceController, reason: String) -> CommandResult {
        CommandResult(disposition: .executed, command: request.command, scope: nil,
                      outcomes: request.resolution.devices.map { DeviceOutcome(device: controller.summary(for: $0), status: .uncertain(reason)) },
                      pendingRequest: nil)
    }

    func dropPending() -> AssistantReply {
        pending = []
        pendingChoice = nil
        sceneAssistant.clearPending()
        return AssistantReply(kind: .info, text: "Cancelled.", source: Self.grammarSource)
    }

    private func runChoice(_ command: DeviceCommand, device: Device, origin: CommandOrigin) async -> AssistantReply {
        pendingChoice = nil
        let request = CommandRequest(resolution: .single(device), command: command, origin: origin, confirmed: true)
        guard let result = await boundedPerform(request) else { return timeoutReply() }
        return reply(for: result, source: Self.grammarSource)
    }

    private func process(_ utterance: String, origin: CommandOrigin) async -> AssistantReply {
        let intent = parser.parse(utterance)
        do {
            AppLog.assistant.info("utterance: \(utterance, privacy: .public) origin=\(String(describing: origin), privacy: .public) parsed=\(Self.intentName(intent), privacy: .public)")
        }
        // Anything but a yes/no leaves a staged scene change behind: a later "yes" must not save it.
        switch intent {
        case .confirm, .cancel: break
        default: sceneAssistant.clearPending()
        }
        // An answer to "which one?": a bare name ("the desk one") keeps the
        // pending command; a full command names both the device and a new command.
        if let choice = pendingChoice {
            switch intent {
            case .command(let query, let command):
                if let picked = pickCandidate(forCommandQuery: query, from: choice.candidates) {
                    return await runChoice(command, device: picked, origin: origin)
                }
            case .unknown:
                if let picked = pickCandidate(DeviceQuery(text: Self.answerText(utterance)), from: choice.candidates) {
                    return await runChoice(choice.command, device: picked, origin: origin)
                }
            default:
                break
            }
        }
        if let reply = await sceneReply(utterance, intent: intent, origin: origin) { return reply }
        if let reply = saveThatReply(utterance, intent: intent, origin: origin) { return reply }
        // With a housekeeper: the parser only keeps confirm/cancel and its
        // fast path; everything else (commands, questions, situations) is the agent's.
        if let housekeeper, housekeeper.isAvailable {
            return await handleWithHousekeeper(utterance, intent: intent, origin: origin, agent: housekeeper)
        }
        return await processWithoutHousekeeper(utterance, intent: intent, origin: origin, usePlanner: true)
    }

    /// The pre-agent flow: parser → planner (unknown phrasing) / Jev → reply.
    /// Also the fallback when the housekeeper could not be reached.
    func processWithoutHousekeeper(_ utterance: String, intent: ParsedIntent, origin: CommandOrigin, usePlanner: Bool) async -> AssistantReply {
        let planner = usePlanner ? self.planner : nil
        switch intent {
        case .confirm:
            guard origin.canConfirm else { return AssistantReply(kind: .info, text: Self.confirmRefusedText, source: Self.grammarSource) }
            if let reply = await runPending() { return reply }
            return AssistantReply(kind: .info, text: "Nothing is waiting for confirmation.", source: Self.grammarSource)
        case .cancel:
            if hasPendingConfirmation || pendingChoice != nil { return dropPending() }
            return AssistantReply(kind: .info, text: "Nothing to cancel.", source: Self.grammarSource)
        case .status(let query):
            return statusReply(query)
        case .stateQuery(let query):
            // Counted from the registry by code: no model, no network.
            return AssistantReply(kind: .status, text: DeviceQueryAnswerer.answer(query, devices: controller.summaries(), listMax: stateQueryListMax),
                                  source: Self.grammarSource)
        case .command(let query, let command):
            if let reply = await compoundReply(utterance, origin: origin) { return reply }
            // A new command supersedes anything still waiting for a yes.
            pending = []
            pendingChoice = nil
            let controller = self.controller
            let seconds = commandDeadline(forDevices: max(controller.resolve(query).devices.count, 1))
            guard let result = await Deadline.run(seconds: seconds, { @MainActor in
                await controller.perform(command, on: query, origin: origin)
            }) else { return timeoutReply() }
            // The grammar understood the command but not the device: Jev picks
            // the device (Stage A only), and the user confirms.
            if let jevDecider, jevDecider.isAvailable {
                switch result.disposition {
                case .nothingToDo:
                    return await decideWithJev(utterance, origin: origin, known: command, candidates: controller.summaries(), fallback: result)
                case .ambiguous(let candidates):
                    return await decideWithJev(utterance, origin: origin, known: command, candidates: candidates, fallback: result)
                default:
                    break
                }
            }
            return reply(for: result, source: Self.grammarSource)
        case .unknown:
            if let jevDecider, jevDecider.isAvailable {
                pending = []
                pendingChoice = nil
                return await routeWithJev(utterance, origin: origin, jev: jevDecider)
            }
            if let planner, planner.isAvailable {
                return await planWithModel(utterance, origin: origin)
            }
            let note = (planner?.unavailableReason ?? jevDecider?.unavailableReason).map { " (\($0))" } ?? ""
            AppLog.assistant.info("utterance not understood origin=\(String(describing: origin), privacy: .public)")
            return AssistantReply(kind: .error, text: Self.notUnderstoodText(utterance, origin: origin, note: note),
                                  source: Self.grammarSource)
        }
    }

    /// A short answer to an ambiguity question ("the desk one", "desk lamp"):
    /// the answer has to CLEARLY single out ONE of the offered candidates.
    /// A partial match is only a suggestion and never picks a device.
    private func pickCandidate(_ query: DeviceQuery, from candidates: [DeviceSummary]) -> Device? {
        let devices = candidates.compactMap { controller.device(id: $0.id) }
        let resolver = DeviceResolver(devices: devices, config: controller.resolverConfig, vocabulary: controller.vocabulary)
        return resolver.resolve(query).onlyDevice
    }

    /// A full new command ("turn on the kitchen light") while a choice is open:
    /// resolve it against ALL devices first, so a command naming something
    /// outside the open choice is never bent onto one of its candidates, nor is
    /// one for a whole set ("turn off everything in the study").
    private func pickCandidate(forCommandQuery query: DeviceQuery, from candidates: [DeviceSummary]) -> Device? {
        switch controller.resolve(query) {
        case .single(let device): return candidates.contains { $0.id == device.id } ? device : nil
        case .set, .briturnGroup: return nil
        case .ambiguous, .none: return pickCandidate(query, from: candidates)
        }
    }

    private func statusReply(_ query: DeviceQuery) -> AssistantReply {
        let resolution = controller.resolve(query)
        let devices = resolution.devices
        guard !devices.isEmpty else {
            return AssistantReply(kind: .error, text: "No device matches that request.", source: Self.grammarSource)
        }
        let text = devices.map { CommandPhrasing.describe(controller.summary(for: $0)) }.joined(separator: ". ") + "."
        return AssistantReply(kind: .status, text: text, source: Self.grammarSource)
    }

    func reply(for result: CommandResult, source: String) -> AssistantReply {
        switch result.disposition {
        case .executed:
            return AssistantReply(kind: .executed, text: result.spokenSummary, result: result, source: source)
        case .needsConfirmation:
            if let request = result.pendingRequest { pending.append(request) }
            return AssistantReply(kind: .needsConfirmation, text: result.spokenSummary, result: result, source: source)
        case .ambiguous(let candidates):
            pendingChoice = (result.command, candidates)
            return AssistantReply(kind: .ambiguous, text: result.spokenSummary, result: result, source: source)
        case .nothingToDo:
            return AssistantReply(kind: .error, text: result.spokenSummary, result: result, source: source)
        }
    }

    // MARK: - Level 2

    func boundedPerform(_ request: CommandRequest) async -> CommandResult? {
        let controller = self.controller
        let seconds = commandDeadline(forDevices: request.resolution.devices.count)
        return await Deadline.run(seconds: seconds) { @MainActor in await controller.perform(request) }
    }

    /// The outer deadline for a command over `count` devices: never shorter
    /// than the controller's own worst case (pre-check, write, retry and
    /// read-back per device, run in parallel batches) plus a grace, so the
    /// controller's per-device report wins the race against "took too long".
    /// The offline speaker recheck and the wait for the latest Keep on list run
    /// before all of that, so their bounds are added.
    func commandDeadline(forDevices count: Int) -> TimeInterval {
        let config = controller.config
        let before = config.offlineRecheckBudget + (controller.sync?.longestRequestWait ?? 0)
        return max(timeouts.command(forDevices: count),
                   before + config.executionBudget(forDevices: count) + AppSettings.defaultControlReplyGrace)
    }

    func timeoutReply() -> AssistantReply {
        let text = Task.isCancelled ? "Cancelled." : "That took too long; the device may still apply it."
        return AssistantReply(kind: Task.isCancelled ? .info : .error, text: text, source: Self.grammarSource)
    }

    private func planWithModel(_ utterance: String, origin: CommandOrigin) async -> AssistantReply {
        guard let planner else {
            return AssistantReply(kind: .error, text: Self.notUnderstoodText(utterance, origin: origin, note: ""),
                                  source: Self.grammarSource)
        }
        let plan: ProposedPlan
        let summaries = controller.summaries()
        let outcome = await Deadline.run(seconds: timeouts.planner) { @MainActor () -> Result<ProposedPlan, PlannerFailure> in
            do { return .success(try await planner.plan(utterance, devices: summaries)) }
            catch { return .failure(PlannerFailure(error)) }
        }
        guard let outcome else {
            AppLog.assistant.error("planner timed out or was cancelled")
            let text = Task.isCancelled ? "Cancelled." : "The planner took too long to plan that. Try rephrasing the request."
            return AssistantReply(kind: Task.isCancelled ? .info : .error, text: text, source: Self.modelSource)
        }
        switch outcome {
        case .success(let proposed):
            plan = proposed
        case .failure(let failure):
            AppLog.assistant.error("planner failed: \(Self.message(for: failure.error), privacy: .public)")
            return AssistantReply(kind: .error, text: "The planner couldn't plan that: \(Self.message(for: failure.error)).", source: Self.modelSource)
        }
        if let question = plan.clarification, plan.steps.isEmpty {
            return AssistantReply(kind: .ambiguous, text: question, source: Self.modelSource)
        }
        guard !plan.steps.isEmpty else {
            return AssistantReply(kind: .error, text: "The model proposed nothing for that request.", source: Self.modelSource)
        }
        // Validate every id against the registry; the model only proposes.
        var requests: [CommandRequest] = []
        var unknownIDs: [String] = []
        var kept: [String] = []
        for step in plan.steps {
            let devices = step.deviceIDs.compactMap { controller.device(id: $0) }
            unknownIDs.append(contentsOf: step.deviceIDs.filter { id in !devices.contains { $0.id == id } })
            // One device is a set too: the model picked it, perhaps as one of "everything". What is set to
            // Keep on is left out of the plan, and named.
            var request = CommandRequest(resolution: .set(devices, scope: .all), command: step.command, origin: .model, confirmed: false)
            let keptIDs = await controller.keptOnIDs(devices, for: request)
            kept += devices.filter { keptIDs.contains($0.id) }.map { "\(controller.summary(for: $0).name) \(OutcomeStatus.keptOn.reason)" }
            let switched = devices.filter { !keptIDs.contains($0.id) }
            guard !switched.isEmpty else { continue }
            request.resolution = .set(switched, scope: .all)
            requests.append(request)
        }
        let keptText = kept.isEmpty ? "" : CommandPhrasing.list(kept, conjunction: "and") + ". "
        if requests.isEmpty, !kept.isEmpty {
            return AssistantReply(kind: .info, text: keptText.trimmingCharacters(in: .whitespaces), source: Self.modelSource)
        }
        if requests.isEmpty {
            return AssistantReply(kind: .error, text: "The model named devices I don't know (\(unknownIDs.joined(separator: ", "))).", source: Self.modelSource)
        }
        let stepNames = requests.map { request in
            "\(request.resolution.devices.map { controller.summary(for: $0).name }.joined(separator: ", ")) -> \(String(describing: request.command))"
        }
        AppLog.assistant.info("planned \(plan.steps.count) step(s), \(requests.count) usable: \(stepNames.joined(separator: " | "), privacy: .public)")
        // A model-authored plan is always confirmed first, whatever its size:
        // the user sees exactly what will run before anything runs.
        pending = requests
        let lines = requests.map { request in
            CommandPhrasing.action(request.command, target: CommandPhrasing.targetPhrase(request.resolution.devices.map(controller.summary(for:)),
                                                                                        scope: DeviceController.scope(of: request.resolution)))
        }
        let text = (plan.summary.isEmpty ? "" : plan.summary + " ") + "Plan: " + lines.joined(separator: "; ") + ". " + keptText + "Go ahead?"
        return AssistantReply(kind: .needsConfirmation, text: text, source: Self.modelSource)
    }

    // MARK: - Jev router

    /// `.unknown` with Jev on: one route call, then
    ///   command   → Jev matcher (device, action), confirmed before it runs;
    ///   query     → DeviceQueryAnswerer (counts from code, never the model);
    ///   inference → the Cloud LLM planner if available (plan confirmed), else
    ///               a hint to configure one — nothing ever runs here;
    ///   other     → the not-understood reply;
    ///   unsure    → the planner if available, else the matcher (old path).
    private func routeWithJev(_ utterance: String, origin: CommandOrigin, jev: JevCommandDecider) async -> AssistantReply {
        let summaries = controller.summaries()
        let outcome = await Deadline.run(seconds: timeouts.planner) { @MainActor in
            await jev.route(utterance, devices: summaries)
        }
        if Task.isCancelled { return AssistantReply(kind: .info, text: "Cancelled.", source: Self.jevSource) }
        let plannerReady = planner?.isAvailable == true
        switch outcome ?? .unsure("it took too long") {
        case .command:
            return await decideWithJev(utterance, origin: origin, known: nil, candidates: summaries, fallback: nil)
        case .query(let query, _):
            return AssistantReply(kind: .status, text: DeviceQueryAnswerer.answer(query, devices: controller.summaries(), listMax: stateQueryListMax),
                                  source: Self.jevSource)
        case .inference:
            if plannerReady { return await planWithModel(utterance, origin: origin) }
            return AssistantReply(kind: .info, text: Self.inferenceNeedsPlannerText(utterance, origin: origin, reason: planner?.unavailableReason),
                                  source: Self.jevSource)
        case .other:
            return AssistantReply(kind: .error, text: Self.notUnderstoodText(utterance, origin: origin, note: ""), source: Self.jevSource)
        case .unsure(let reason):
            AppLog.assistant.info("jev route unsure: \(reason, privacy: .public)")
            if plannerReady { return await planWithModel(utterance, origin: origin) }
            return await decideWithJev(utterance, origin: origin, known: nil, candidates: summaries, fallback: nil)
        }
    }

    // MARK: - Jev decider

    /// Jev chooses (device, then action); the coordinator turns an accepted
    /// choice into a PROPOSAL that waits for "yes" — exactly like a model plan.
    /// Below gate, unmeasured or failed: fall back to the parser's answer and
    /// ask the user, offering what Jev leaned to. Nothing runs on a guess.
    private func decideWithJev(_ utterance: String, origin: CommandOrigin, known: DeviceCommand?,
                               candidates: [DeviceSummary], fallback: CommandResult?) async -> AssistantReply {
        guard let jevDecider else {
            return AssistantReply(kind: .error, text: Self.notUnderstoodText(utterance, origin: origin, note: ""), source: Self.grammarSource)
        }
        let heard = Self.heardText(utterance, origin: origin)
        let outcome = await Deadline.run(seconds: timeouts.planner) { @MainActor in
            await jevDecider.decide(utterance, devices: candidates, known: known)
        }
        guard let outcome else {
            if Task.isCancelled { return AssistantReply(kind: .info, text: "Cancelled.", source: Self.jevSource) }
            return jevFallback(JevCommandDecider.Unsure(reason: "it took too long", devices: [], device: nil, actions: [], missingValue: nil),
                               heard: heard, utterance: utterance, origin: origin, known: known, candidates: candidates, fallback: fallback)
        }
        switch outcome {
        case .accepted(let summary, let command, let deviceStrength, let actionStrength):
            guard let device = controller.device(id: summary.id) else {
                return AssistantReply(kind: .error, text: "Jev named a device I don't know.", source: Self.jevSource)
            }
            // Always confirmed first, whatever DeviceController's count threshold says.
            pendingChoice = nil
            pending = [CommandRequest(resolution: .single(device), command: command, origin: .model, confirmed: false)]
            let action = CommandPhrasing.action(command, target: CommandPhrasing.targetPhrase([summary], scope: nil))
            let measured = [deviceStrength, actionStrength].compactMap { $0 }.min().map { " (\(JevCommandDecider.percent($0)) sure)" } ?? ""
            return AssistantReply(kind: .needsConfirmation, text: "\(heard). Jev matched: \(action)\(measured). Go ahead?", source: Self.jevSource)
        case .unsure(let unsure):
            return jevFallback(unsure, heard: heard, utterance: utterance, origin: origin, known: known, candidates: candidates, fallback: fallback)
        }
    }

    private func jevFallback(_ unsure: JevCommandDecider.Unsure, heard: String, utterance: String, origin: CommandOrigin,
                             known: DeviceCommand?, candidates: [DeviceSummary], fallback: CommandResult?) -> AssistantReply {
        AppLog.assistant.info("jev failed open: \(unsure.reason, privacy: .public)")
        let lead = "\(Self.jevUnsureLead) (\(unsure.reason))"
        // A device was settled but not the action / value: ask about the action.
        if let device = unsure.device, known == nil {
            if let action = unsure.missingValue {
                return AssistantReply(kind: .ambiguous, text: "\(heard). \(lead) — to \(action.phrase) of \(device.name), say the value too (for example \u{201C}set \(device.name) to 50\u{201D}).",
                                      source: Self.jevSource)
            }
            if !unsure.actions.isEmpty {
                let options = CommandPhrasing.list(unsure.actions.map { "\($0.phrase) \(device.name)" }, conjunction: "or")
                return AssistantReply(kind: .ambiguous, text: "\(heard). \(lead) — did you mean \(options)?", source: Self.jevSource)
            }
        }
        // Devices Jev leaned to; for an ambiguous request, the parser's own candidates.
        var suggestions = unsure.devices
        if suggestions.isEmpty, let fallback, case .ambiguous(let options) = fallback.disposition { suggestions = options }
        if let known, !suggestions.isEmpty {
            if suggestions.count == 1, let device = controller.device(id: suggestions[0].id) {
                // One suggestion: still a proposal that waits for "yes".
                pending = [CommandRequest(resolution: .single(device), command: known, origin: .model, confirmed: false)]
                let action = CommandPhrasing.action(known, target: suggestions[0].name)
                return AssistantReply(kind: .needsConfirmation, text: "\(heard). \(lead) — did you mean: \(action)?", source: Self.jevSource)
            }
            // The user answers by name; the existing choice flow runs only what they pick.
            pendingChoice = (known, suggestions)
            let names = CommandPhrasing.list(suggestions.map(\.name), conjunction: "or")
            return AssistantReply(kind: .ambiguous, text: "\(heard). \(lead) — did you mean \(names)?", source: Self.jevSource)
        }
        if !suggestions.isEmpty {
            let names = CommandPhrasing.list(suggestions.map(\.name), conjunction: "or")
            return AssistantReply(kind: .ambiguous, text: "\(heard). \(lead) — did you mean \(names)? Say the device and what to do.", source: Self.jevSource)
        }
        if let fallback {
            return AssistantReply(kind: .error, text: "\(lead). \(fallback.spokenSummary)", result: fallback, source: Self.jevSource)
        }
        return AssistantReply(kind: .error, text: "\(Self.notUnderstoodText(utterance, origin: origin, note: "")) \(lead).", source: Self.jevSource)
    }

}

/// A planner error carried across the Deadline boundary (Error is not Sendable).
struct PlannerFailure: Error, @unchecked Sendable {
    let error: Error
    init(_ error: Error) { self.error = error }
    var localizedDescription: String { error.localizedDescription }
}
