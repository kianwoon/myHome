// baseline-guard:allow new source file, no prior baseline
// The housekeeper's "run automatically" arguments for create_scene / update_scene:
// a time ("HH:mm", 24-hour) and days ("daily", "weekdays", "weekends" or day
// names). They only STAGE a change like every other scene edit; the household's
// yes saves it, and a scene trigger can never be added from a link or launch argument.
import Foundation

// allow-hardcode: tool schemas and error wording are the model-facing contract.
extension HousekeeperTools {
    nonisolated static let triggerItemSchema: JSONValue = schema([
        "time": property("string", "24-hour time HH:mm, e.g. 23:30 for 11:30 pm, 09:00 for 9 am"),
        "days": stringList("daily, weekdays, weekends, or day names (mon, tue, ...). Omit for every day."),
    ], required: ["time"])

    nonisolated static func triggersProperty(_ description: String) -> JSONValue {
        property("array", description, items: triggerItemSchema)
    }

    /// nil when the argument is absent (leave things alone); an empty list when it is `[]` (clear them).
    static func triggerSpecs(_ value: JSONValue?) -> Result<[TriggerSpec]?, ArgumentProblem> {
        switch value {
        case nil, .null?: return .success(nil)
        case .array(let items)?:
            var specs: [TriggerSpec] = []
            for item in items {
                switch triggerSpec(item) {
                case .success(let spec): specs.append(spec)
                case .failure(let problem): return .failure(problem)
                }
            }
            return .success(specs)
        default: return .failure(ArgumentProblem(message: "triggers must be an array of {time: \"HH:mm\", days}"))
        }
    }

    private static func triggerSpec(_ item: JSONValue) -> Result<TriggerSpec, ArgumentProblem> {
        let timeText: String?
        var dayWords: [String] = []
        switch item {
        case .string(let text): timeText = text
        case .object(let object):
            timeText = object["time"]?.stringValue
            dayWords = strings(object["days"])
        default: timeText = nil
        }
        guard let timeText, let time = SceneTrigger.parseTime(timeText) else {
            return .failure(ArgumentProblem(message: "a trigger needs time as 24-hour HH:mm, e.g. 23:30"))
        }
        guard !dayWords.isEmpty else { return .success(TriggerSpec(hour: time.hour, minute: time.minute)) }
        guard let days = SceneTrigger.parseDays(dayWords) else {
            return .failure(ArgumentProblem(message: "days must be daily, weekdays, weekends or day names such as mon, tue"))
        }
        return .success(TriggerSpec(hour: time.hour, minute: time.minute, days: days))
    }
}
