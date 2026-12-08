import Foundation
import TuyaCloud

/// cloudstatus, specs / codemap and dplast: read-only cloud lookups whose
/// results (but for dplast) are cached into the roster
/// (bridge.py handle_cloudstatus :3047, handle_specs :2945, handle_dplast :3419).
extension NativeBridge {
    // MARK: - cloudstatus

    /// Each device's cloud connect status, for one id or the whole roster.
    func handleCloudStatus(_ request: TuyaJSONObject) async -> TuyaJSONObject {
        let targets: [RosterEntry]
        switch targetEntries(request) {
        case .failure(let failure): return failure.reply
        case .success(let found): targets = found
        }
        switch await cloud({ try await $0.deviceOnline() }) {
        case .failed(_, let hint):
            return Reply.failure(texts(.cloudStatusFailed), hint: hint)
        case .value(let mapping):
            var status = TuyaJSONObject()
            for target in targets {
                if let id = target.id, let online = mapping[id] { status[id] = .bool(online) }
            }
            guard !status.isEmpty else { return Reply.failure(texts(.cloudStatusFailed), hint: signinHint) }
            return Reply.ok([("status", .object(status))])
        }
    }

    /// The devices a request addresses: its `id`, or every roster device.
    private func targetEntries(_ request: TuyaJSONObject) -> Result<[RosterEntry], FailureReply> {
        let all = entries()
        guard let raw = request["id"], !raw.isNull else { return .success(all) }
        guard let id = raw.stringValue else { return .failure(FailureReply(Reply.failure(texts(.badDeviceId)))) }
        let found = all.filter { $0.id == id }
        return found.isEmpty ? .failure(FailureReply(Reply.failure(texts(.unknownDevice)))) : .success(found)
    }

    // MARK: - specs / codemap

    /// Capability metadata (dp specs and the code -> dp map) from the app's
    /// product schema, cached into the roster. A bulk call skips devices that
    /// already carry a spec unless `refresh` is set; one id always refreshes.
    func handleSpecs(_ request: TuyaJSONObject) async -> TuyaJSONObject {
        let targets: [RosterEntry]
        switch targetEntries(request) {
        case .failure(let failure): return failure.reply
        case .success(let found): targets = found
        }
        let single = request["id"].map { !$0.isNull } ?? false
        let refresh = request["refresh"]?.isTruthy ?? false
        let wanted = targets.filter { target in
            single || refresh || !(target.raw["spec"]?.isTruthy ?? false)
        }
        guard !wanted.isEmpty else { return Reply.ok([("updated", .int(0))]) }
        let productIds = wanted.compactMap { $0.raw["product_id"]?.stringValue }
        switch await cloud({ try await $0.productSpecs(productIds: productIds) }) {
        case .failed(_, let hint):
            return Reply.failure(texts(.specFetchFailed), hint: hint)
        case .value(let specs):
            var fetched: [String: TuyaProductSpec] = [:]
            for target in wanted {
                guard let id = target.id, let productId = target.raw["product_id"]?.stringValue,
                      let spec = specs[productId] else { continue }
                fetched[id] = spec
            }
            guard !fetched.isEmpty else { return Reply.failure(texts(.specFetchFailed), hint: signinHint) }
            do {
                try roster.update { list in
                    for index in list.indices {
                        guard case .object(var object) = list[index], let id = object["id"]?.stringValue,
                              let spec = fetched[id] else { continue }
                        object["spec"] = Self.specJSON(spec)
                        object["codes"] = Self.codesJSON(spec)
                        list[index] = .object(object)
                    }
                }
            } catch {
                return writeFailure(error)
            }
            return Reply.ok([("updated", .int(fetched.count))])
        }
    }

    /// dp id order, numbers first and ascending (the schema's own order).
    private static func sortedDPIds<Value>(_ map: [String: Value]) -> [String] {
        map.keys.sorted { (Int($0) ?? Int.max, $0) < (Int($1) ?? Int.max, $1) }
    }

    static func specJSON(_ spec: TuyaProductSpec) -> TuyaJSON {
        let members = sortedDPIds(spec.spec).compactMap { id -> (String, TuyaJSON)? in
            guard let dp = spec.spec[id], let data = try? JSONEncoder().encode(dp),
                  let json = try? TuyaJSON.parse(data) else { return nil }
            return (id, json)
        }
        return .pairs(members)
    }

    static func codesJSON(_ spec: TuyaProductSpec) -> TuyaJSON {
        let ordered = spec.codes.keys.sorted { (Int(spec.codes[$0] ?? "") ?? Int.max, $0) < (Int(spec.codes[$1] ?? "") ?? Int.max, $1) }
        return .pairs(ordered.map { ($0, .string(spec.codes[$0] ?? "")) })
    }

    // MARK: - dplast

    /// The newest cloud-logged change of one dp (default dp 1).
    func handleDPLast(_ request: TuyaJSONObject) async -> TuyaJSONObject {
        guard let id = request.string("id"), entry(id) != nil else { return Reply.failure(texts(.unknownDevice)) }
        let dpId: String
        switch request["dp"] {
        case nil: dpId = config.bridge.defaultDPId
        case .string(let text)?: dpId = text
        case .int(let number)?: dpId = String(number)
        default: return Reply.failure(texts(.badDP))
        }
        guard !dpId.isEmpty, dpId.allSatisfy(\.isASCII), dpId.allSatisfy(\.isNumber) else {
            return Reply.failure(texts(.badDP))
        }
        let lookback = config.bridge.dpLogLookbackSeconds
        let limit = config.bridge.dpLogLimit
        switch await cloud({ try await $0.dpLastChange(deviceId: id, dpId: dpId, lookbackSeconds: lookback, limit: limit) }) {
        case .failed(let code, _):
            return Reply.failure(code.isEmpty ? texts(.dpLogFailed) : code)
        case .value(let change):
            return Reply.ok([
                ("dpId", .string(change.dpId)),
                ("value", change.value.map { .bool($0) } ?? .null),
                ("at", change.at.map { .int($0) } ?? .null)
            ])
        }
    }
}

/// A prepared failure reply carried through a `Result`.
struct FailureReply: Error {
    let reply: TuyaJSONObject

    init(_ reply: TuyaJSONObject) { self.reply = reply }
}
