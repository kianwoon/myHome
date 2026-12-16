import AppIntents
import Foundation

/// "Turn <target> on/off": switches one device, light group or room, headless.
struct SetPowerIntent: AppIntent {
    static var title: LocalizedStringResource = "intent.setPower.title"
    static var description = IntentDescription("intent.setPower.description")
    static var openAppWhenRun = false

    @Parameter(title: "intent.setPower.target")
    var target: HomeTargetEntity

    @Parameter(title: "intent.setPower.on")
    var on: Bool

    init() {}

    init(on: Bool) {
        self.on = on
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let services = HomeServices.shared
        await services.prepareForRequest()
        let toolbox = HomeToolbox(context: services.context)
        guard let found = toolbox.targets.target(key: target.id) else {
            return .result(dialog: IntentDialog(LocalizedStringResource("intent.power.notFound \(target.name)")))
        }
        let name = found.name
        switch await toolbox.setPower(found, on: on) {
        case .done:
            return .result(dialog: IntentDialog(on ? LocalizedStringResource("intent.power.on \(name)")
                                                   : LocalizedStringResource("intent.power.off \(name)")))
        case .partial(let count, let total):
            return .result(dialog: IntentDialog(LocalizedStringResource("intent.power.partial \(name) \(count) \(total)")))
        case .refusedKeepOn:
            return .result(dialog: IntentDialog(LocalizedStringResource("intent.power.keptOn \(name)")))
        case .doneKeeping(let names):
            let kept = ListFormatter.localizedString(byJoining: names)
            return .result(dialog: IntentDialog(LocalizedStringResource("intent.power.keptSome \(name) \(kept)")))
        case .failed(let reason):
            return .result(dialog: IntentDialog(Self.failure(reason, name: name)))
        }
    }

    private static func failure(_ reason: String, name: String) -> LocalizedStringResource {
        switch reason {
        case "offline": return "intent.power.offline \(name)"
        case "no_power_control": return "intent.power.noControl \(name)"
        case "busy": return "intent.power.busy \(name)"
        case "no_response": return "intent.power.noResponse \(name)"
        default: return "intent.power.failed \(name)"
        }
    }
}
