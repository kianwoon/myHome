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
        let ids = targets.compactMap(\.id)
        let outcome: RemoteOutcome<[String: Bool]> = await remote(
            iot: { await self.iotConnectStatus($0, ids: ids) },
            appAPI: { account in
                let mapping = try await account.deviceOnline()
                let wanted = mapping.filter { ids.contains($0.key) }
                guard !wanted.isEmpty else { throw RemoteMiss(self.texts(.badResponse)) }
                return wanted
            })
        switch outcome {
        case .failed(let failure):
            // No usable IoT Core credentials: the bridge's make_cloud failure, with no hint.
            if case .noIoT(let detail) = failure.cause {
                return Reply.failure(texts(.cloudRequestFailed) + detail, [(Self.cloudCapableKey, .bool(true))])
            }
            return Reply.failure(texts(.cloudStatusFailed), hint: failure.hint, Self.unreachedPairs(failure.unreached))
        case .value(let mapping, _):
            var status = TuyaJSONObject()
            for id in ids {
                if let online = mapping[id] { status[id] = .bool(online) }
            }
            var pairs: [(String, TuyaJSON)] = [("status", .object(status))]
            if let reports = await cloudReports(ids: ids) { pairs.append((Self.cloudReportsKey, .object(reports))) }
            return Reply.ok(pairs)
        }
    }

    /// The reply key of each device's last cloud report, beside `status`.
    public static let cloudReportsKey = "reports"
    /// Inside one report: `dpMaxTime` in milliseconds, and the kept power value.
    public static let reportLastReportKey = "lastReportMs"
    public static let reportPowerKey = "power"

    /// The cloud's last report (and kept power) per device, from the App API device list. Best
    /// effort: no account, a failed call or a list without such data leaves the key out, and the
    /// reply is otherwise unchanged. The report is a separate fact from online or offline.
    private func cloudReports(ids: [String]) async -> TuyaJSONObject? {
        let usual = config.bridge.defaultDPId
        let fans = Dictionary(entries().compactMap { entry in
            entry.id.flatMap { id in entry.fanPowerDpId.map { (id, $0) } }
        }, uniquingKeysWith: { first, _ in first })
        guard case .value(let all) = await cloud({ try await $0.deviceReports(powerDpId: { fans[$0] ?? usual }) }) else { return nil }
        var reports = TuyaJSONObject()
        for id in ids {
            guard let report = all[id] else { continue }
            var pairs: [(String, TuyaJSON)] = []
            if let stamp = report.lastReportMilliseconds { pairs.append((Self.reportLastReportKey, .int(stamp))) }
            if let power = report.power { pairs.append((Self.reportPowerKey, .bool(power))) }
            reports[id] = .object(TuyaJSONObject(pairs))
        }
        return reports.isEmpty ? nil : reports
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
        let ids = wanted.compactMap(\.id)
        let productIds = wanted.compactMap { $0.raw["product_id"]?.stringValue }
        let outcome: RemoteOutcome<[String: FetchedSpec]> = await remote(
            iot: { await self.iotSpecs($0, ids: ids) },
            appAPI: { account in
                let specs = try await account.productSpecs(productIds: productIds)
                var found: [String: FetchedSpec] = [:]
                for target in wanted {
                    guard let id = target.id, let productId = target.raw["product_id"]?.stringValue,
                          let spec = specs[productId] else { continue }
                    found[id] = (Self.specJSON(spec), Self.codesJSON(spec))
                }
                guard !found.isEmpty else { throw RemoteMiss(self.texts(.badResponse)) }
                return found
            })
        var fetched: [String: FetchedSpec] = [:]
        var hint: String?
        switch outcome {
        case .value(let found, _):
            fetched = found
        case .failed(let failure):
            if case .noIoT(let detail) = failure.cause { return cloudFailureReply(detail) }
            hint = failure.hint
        }
        if !fetched.isEmpty {
            do {
                try roster.update { list in
                    for index in list.indices {
                        guard case .object(var object) = list[index], let id = object["id"]?.stringValue,
                              let spec = fetched[id] else { continue }
                        object["spec"] = spec.spec
                        object["codes"] = spec.codes
                        list[index] = .object(object)
                    }
                }
            } catch {
                return writeFailure(error)
            }
        }
        if fetched.isEmpty { return Reply.failure(texts(.specFetchFailed), hint: hint) }
        return Reply.ok([("updated", .int(fetched.count))])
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
