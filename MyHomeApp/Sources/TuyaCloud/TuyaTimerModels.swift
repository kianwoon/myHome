import Foundation

/// One dp assignment inside a timer point (IoT Core `functions` shape).
public struct TuyaTimerFunction: Sendable, Codable, Equatable {
    public var code: String
    public var value: TuyaJSON

    public init(code: String, value: TuyaJSON) {
        self.code = code
        self.value = value
    }
}

/// One scheduled point: a clock time and the dps to apply.
public struct TuyaTimerInstruct: Sendable, Codable, Equatable {
    public var time: String
    public var functions: [TuyaTimerFunction]

    public init(time: String, functions: [TuyaTimerFunction]) {
        self.time = time
        self.functions = functions
    }
}

/// Body for creating or replacing one timer group (IoT Core timer shape).
public struct TuyaTimerBody: Sendable, Codable, Equatable {
    public var category: String
    /// Seven-character weekday mask, Monday first.
    public var loops: String
    public var timeZone: String
    public var aliasName: String?
    public var instruct: [TuyaTimerInstruct]

    public init(category: String, loops: String, timeZone: String, aliasName: String? = nil,
                instruct: [TuyaTimerInstruct]) {
        self.category = category
        self.loops = loops
        self.timeZone = timeZone
        self.aliasName = aliasName
        self.instruct = instruct
    }

    private enum CodingKeys: String, CodingKey {
        case category, loops, instruct
        case timeZone = "time_zone"
        case aliasName = "alias_name"
    }
}

/// One timer inside a group, normalised from the app's DpTimerListBean.
public struct TuyaTimer: Sendable, Codable, Equatable {
    public var time: String
    public var loops: String
    public var status: TuyaJSON
    public var aliasName: String
    public var functions: [TuyaTimerFunction]

    /// For a host that reads timers from another source (the IoT Core REST shape).
    public init(time: String, loops: String, status: TuyaJSON, aliasName: String, functions: [TuyaTimerFunction]) {
        self.time = time
        self.loops = loops
        self.status = status
        self.aliasName = aliasName
        self.functions = functions
    }

    private enum CodingKeys: String, CodingKey {
        case time, loops, status, functions
        case aliasName = "alias_name"
    }
}

public struct TuyaTimerGroup: Sendable, Codable, Equatable {
    public var id: String
    public var timers: [TuyaTimer]

    public init(id: String, timers: [TuyaTimer]) {
        self.id = id
        self.timers = timers
    }
}

public struct TuyaTimerCategory: Sendable, Codable, Equatable {
    public var category: TuyaJSON
    public var status: TuyaJSON

    public init(category: TuyaJSON, status: TuyaJSON) {
        self.category = category
        self.status = status
    }
}

/// One category with its timer groups.
public struct TuyaTimerEntry: Sendable, Codable, Equatable {
    public var category: TuyaTimerCategory
    public var groups: [TuyaTimerGroup]

    public init(category: TuyaTimerCategory, groups: [TuyaTimerGroup]) {
        self.category = category
        self.groups = groups
    }

    /// Category name as text ("" when absent).
    public var categoryName: String { category.category.stringValue ?? "" }
}

extension TuyaTimerEntry {
    /// App DpTimerListBean list -> IoT Core category/group/timer shape.
    static func normalise(_ result: TuyaJSON) -> [TuyaTimerEntry] {
        guard let beans = result.arrayValue else { return [] }
        return beans.compactMap { bean in
            guard let object = bean.objectValue else { return nil }
            let category: TuyaTimerCategory
            if let raw = object["category"]?.objectValue {
                category = TuyaTimerCategory(category: raw["category"] ?? .string(""),
                                             status: raw["status"] ?? .int(1))
            } else {
                category = TuyaTimerCategory(category: .string(Self.text(object["category"])),
                                             status: .int(1))
            }
            let groups = (object["groups"]?.arrayValue ?? []).compactMap { group -> TuyaTimerGroup? in
                guard let groupObject = group.objectValue else { return nil }
                let timers = (groupObject["timers"]?.arrayValue ?? []).compactMap { timer in
                    timer.objectValue.map(normaliseTimer)
                }
                let id = text(groupObject["id"]).isEmpty ? text(groupObject["groupId"]) : text(groupObject["id"])
                return TuyaTimerGroup(id: id, timers: timers)
            }
            return TuyaTimerEntry(category: category, groups: groups)
        }
    }

    private static func normaliseTimer(_ timer: TuyaJSONObject) -> TuyaTimer {
        var dps = timer["dps"]
        if case .string(let encoded)? = dps {
            dps = (try? TuyaJSON.parse(encoded)) ?? .object(TuyaJSONObject())
        }
        let members = dps?.objectValue?.members ?? []
        let alias = text(timer["aliasName"]).isEmpty ? text(timer["alias_name"]) : text(timer["aliasName"])
        return TuyaTimer(
            time: text(timer["time"]),
            loops: text(timer["loops"]),
            status: timer["status"] ?? .int(1),
            aliasName: alias,
            functions: members.map { TuyaTimerFunction(code: $0.key, value: $0.value) })
    }

    /// Python str(value or ""): empty for falsy and for containers.
    static func text(_ value: TuyaJSON?) -> String {
        guard let value = value, value.isTruthy else { return "" }
        return value.pythonString ?? ""
    }
}

extension TuyaTimerBody {
    /// IoT Core instruct[time/functions] -> the app's [{time, dps}] JSON
    /// string. Entries with an empty code are skipped; a repeated code keeps
    /// its first position with the last value.
    func instructJSON() -> String {
        let points = instruct.map { point -> TuyaJSON in
            var dps = TuyaJSONObject()
            for function in point.functions where !function.code.isEmpty {
                dps[function.code] = function.value
            }
            return .object(TuyaJSONObject([("time", .string(point.time)), ("dps", .object(dps))]))
        }
        return TuyaJSON.array(points).compactString()
    }
}
