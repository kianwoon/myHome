import BriturnLAN
import Foundation
import TuyaCloud

/// The Briturn (Zengge) lights: scan, set, group assignment and group set
/// (bridge.py handle_briturnscan :973, handle_briturnset :1239,
/// handle_briturngroup :1359, handle_briturnsetgroup :1393). The wire work is
/// `BriturnLANClient`'s; these commands resolve roster entries and shape replies.
extension NativeBridge {
    /// A Briturn roster entry with an address, or the bridge's failure reply.
    func briturnTarget(_ request: TuyaJSONObject) -> Result<(id: String, ip: String), FailureReply> {
        guard let id = request.string("id"), let found = entry(id),
              found.raw["category"]?.stringValue == config.bridge.briturnCategory else {
            return .failure(FailureReply(Reply.failure(texts(.briturnUnknown))))
        }
        guard let ip = found.ip else { return .failure(FailureReply(Reply.failure(texts(.noKnownIP)))) }
        return .success((id, ip))
    }

    /// The failure reply for a thrown Briturn error (its own text, or the type name).
    func briturnFailure(_ error: Error) -> TuyaJSONObject {
        if let known = error as? BriturnLANError { return Reply.failure(known.message) }
        return Reply.failure(String(describing: type(of: error)))
    }

    // MARK: - briturnscan

    /// Discovers lights and upserts them by normalised MAC: absent ones stay,
    /// existing names survive, address and version are refreshed, and an entry of
    /// another category is never touched even when its id collides.
    func handleBriturnScan(_ request: TuyaJSONObject) async -> TuyaJSONObject {
        let window = config.bridge.briturnScanTimeout.clamp(request["timeout"]?.pythonFloat)
        let found = await deps.briturn.discover(window: window)
        var added = 0
        var updated = 0
        let bridge = config.bridge
        do {
            try roster.update { fresh in
                for device in found {
                    let suffix = String(device.mac.suffix(bridge.briturnNameSuffixLength))
                    let index = fresh.firstIndex { $0.objectValue?["id"]?.stringValue == device.id }
                    guard let at = index, case .object(var object) = fresh[at] else {
                        fresh.append(.pairs([
                            ("id", .string(device.id)), ("name", .string(bridge.briturnNamePrefix + suffix)),
                            ("ip", .string(device.ip)), ("version", .string(device.version)),
                            ("category", .string(bridge.briturnCategory))
                        ]))
                        added += 1
                        continue
                    }
                    guard object["category"]?.stringValue == bridge.briturnCategory else { continue }
                    var changed = false
                    if !device.ip.isEmpty, object["ip"]?.stringValue != device.ip {
                        object["ip"] = .string(device.ip)
                        changed = true
                    }
                    if !device.version.isEmpty, object["version"]?.stringValue != device.version {
                        object["version"] = .string(device.version)
                        changed = true
                    }
                    if !(object["name"]?.isTruthy ?? false) {
                        object["name"] = .string(bridge.briturnNamePrefix + suffix)
                        changed = true
                    }
                    if changed {
                        fresh[at] = .object(object)
                        updated += 1
                    }
                }
            }
        } catch {
            return writeFailure(error)
        }
        return Reply.ok([("found", .int(found.count)), ("added", .int(added)), ("updated", .int(updated))])
    }

    // MARK: - set fields

    /// What a set request asks for, read the way bridge.py reads it.
    struct BriturnWanted {
        var on: Bool?
        var rgb: (r: Int, g: Int, b: Int)?
        var cct: Double?
        var brightness: Double?
        var white: Int?
    }

    /// Parses the power / colour / cct / brightness / white fields; a failure is the reply to send.
    func briturnWanted(_ request: TuyaJSONObject) -> Result<BriturnWanted, FailureReply> {
        var wanted = BriturnWanted()
        let wantCct = request.has("cct")
        if request.has("on") { wanted.on = request["on"]?.isTruthy ?? false }
        if ["r", "g", "b"].contains(where: request.has) && !wantCct {
            wanted.rgb = (channel(request, "r"), channel(request, "g"), channel(request, "b"))
        }
        if request.has("w") { wanted.white = channel(request, "w") }
        if request.has("brightness") {
            guard let value = request["brightness"]?.pythonFloat else {
                return .failure(FailureReply(Reply.failure(wantCct ? texts(.briturnCctNumbers) : texts(.briturnBrightness))))
            }
            wanted.brightness = value
        }
        if wantCct {
            guard let value = request["cct"]?.pythonFloat else {
                return .failure(FailureReply(Reply.failure(texts(.briturnCctNumbers))))
            }
            wanted.cct = value
        }
        if wanted.on == nil && wanted.rgb == nil && wanted.brightness == nil && wanted.cct == nil {
            return .failure(FailureReply(Reply.failure(texts(.briturnNothingToSet))))
        }
        return .success(wanted)
    }

    /// One colour channel clamped to a byte; 0 when it is not a number.
    private func channel(_ request: TuyaJSONObject, _ key: String) -> Int {
        min(max(request[key]?.pythonInt ?? 0, 0), 255)
    }

    // MARK: - briturnset

    func handleBriturnSet(_ request: TuyaJSONObject) async -> TuyaJSONObject {
        let target: (id: String, ip: String)
        switch briturnTarget(request) {
        case .failure(let failure): return failure.reply
        case .success(let found): target = found
        }
        let wanted: BriturnWanted
        switch briturnWanted(request) {
        case .failure(let failure): return failure.reply
        case .success(let parsed): wanted = parsed
        }
        do {
            let result = try await deps.briturn.set(ip: target.ip, on: wanted.on, rgb: wanted.rgb, cct: wanted.cct,
                                                    brightness: wanted.brightness, white: wanted.white)
            let status: TuyaJSONObject
            if let state = result.status {
                status = Self.statusReply(state)
            } else {
                status = Reply.failure(result.statusError ?? "")
            }
            return Reply.ok([("packets", .int(result.packets)), ("status", .object(status))])
        } catch {
            return briturnFailure(error)
        }
    }

    /// The `briturnstatus` reply for a parsed state frame.
    static func statusReply(_ state: BriturnStatus) -> TuyaJSONObject {
        Reply.ok([
            ("on", .bool(state.on)), ("raw_power", .int(state.rawPower)), ("mode", .int(state.mode)),
            ("w", .int(state.w)), ("cool", .int(state.cool)), ("firmware", .int(state.firmware)),
            ("r", .int(state.r)), ("g", .int(state.g)), ("b", .int(state.b))
        ])
    }

    // MARK: - groups

    /// Assigns one light to a named group; empty clears it.
    func handleBriturnGroup(_ request: TuyaJSONObject) -> TuyaJSONObject {
        let target: (id: String, ip: String)
        switch briturnTarget(request) {
        case .failure(let failure): return failure.reply
        case .success(let found): target = found
        }
        guard let raw = request.string("group") else { return Reply.failure(texts(.briturnGroupType)) }
        let group = String(raw.trimmingCharacters(in: .whitespacesAndNewlines).prefix(config.bridge.groupMaxLength))
        do {
            try roster.update { list in
                for index in list.indices {
                    guard case .object(var object) = list[index], object["id"]?.stringValue == target.id else { continue }
                    object["group"] = group.isEmpty ? nil : .string(group)
                    list[index] = .object(object)
                    return
                }
            }
        } catch {
            return writeFailure(error)
        }
        return Reply.ok([("id", .string(target.id)), ("group", group.isEmpty ? .null : .string(group))])
    }

    /// The addressable lights of a group: Briturn category, that group, an address.
    func briturnMembers(group: String) -> [BriturnGroupMember] {
        entries().compactMap { member in
            guard member.raw["category"]?.stringValue == config.bridge.briturnCategory,
                  member.raw["group"]?.stringValue == group, let id = member.id, let ip = member.ip else { return nil }
            return BriturnGroupMember(id: id, ip: ip)
        }
    }

    /// The same set to every light of a group; one that is offline is reported, never aborts the group.
    func handleBriturnSetGroup(_ request: TuyaJSONObject) async -> TuyaJSONObject {
        guard let raw = request.string("group"),
              case let group = raw.trimmingCharacters(in: .whitespacesAndNewlines), !group.isEmpty else {
            return Reply.failure(texts(.briturnGroupRequired))
        }
        let wanted: BriturnWanted
        switch briturnWanted(request) {
        case .failure(let failure): return failure.reply
        case .success(let parsed): wanted = parsed
        }
        let members = briturnMembers(group: group)
        do {
            let outcome = try await deps.briturn.setGroup(members: members, on: wanted.on, rgb: wanted.rgb,
                                                          cct: wanted.cct, brightness: wanted.brightness,
                                                          white: wanted.white)
            return groupReply(group: group, members: members, outcome: outcome.mapValues { .bool($0) },
                              applied: outcome.values.filter { $0 }.count)
        } catch {
            return briturnFailure(error)
        }
    }

    /// `{ok, group, members, applied, results}` with results in member order.
    func groupReply(group: String, members: [BriturnGroupMember], outcome: [String: TuyaJSON],
                    applied: Int) -> TuyaJSONObject {
        let results = TuyaJSONObject(members.compactMap { member in outcome[member.id].map { (member.id, $0) } })
        return Reply.ok([("group", .string(group)), ("members", .int(members.count)),
                         ("applied", .int(applied)), ("results", .object(results))])
    }
}
