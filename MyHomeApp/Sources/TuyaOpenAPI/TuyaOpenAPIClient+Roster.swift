import Foundation

/// The device roster (tinytuya `getdevices(False)`): the same listing calls,
/// paging, user fan-out, merge and field filter, so the entries match.
extension TuyaOpenAPIClient {
    /// Every device on the account, filtered to the entry shape tinytuya's
    /// `filter_devices` builds (name, id, key, mac, factory info, `rosterFields`).
    ///
    /// With `apiDeviceID` set the users are found from those devices and each
    /// user's device list is read; otherwise the all-devices listing is read and
    /// then re-read per user to pick up local keys and gateway ids.
    public func getdevices() async throws -> [OAObject] {
        try await requireToken()
        let roster: [OAJSON]
        if let ids = credentials.apiDeviceID, !ids.isEmpty {
            roster = try await rosterByDeviceIDs(ids)
        } else {
            roster = try await rosterOfAllDevices()
        }
        return try await filterDevices(roster)
    }

    // MARK: - Listing

    private func rosterByDeviceIDs(_ ids: String) async throws -> [OAJSON] {
        var uids: [String] = []
        for part in ids.split(separator: ",", omittingEmptySubsequences: false) {
            let deviceID = part.trimmingCharacters(in: .whitespacesAndNewlines)
            if deviceID.isEmpty { continue }
            if let uid = try await uid(forDevice: deviceID), !uids.contains(uid) { uids.append(uid) }
        }
        guard !uids.isEmpty else {
            throw TuyaOpenAPIError.tinytuya(TuyaOpenAPIErrorNumber.cloud, TuyaOpenAPIWire.noUID, config: config)
        }
        var merged = OAObject()
        for uid in uids {
            guard let run = try await platform(TuyaOpenAPIPaths.userDevices(uid)), let object = run.objectValue else {
                throw TuyaOpenAPIError.noResponse
            }
            for pair in object.pairs {
                if let existing = merged[TuyaOpenAPIKeys.result], pair.key == TuyaOpenAPIKeys.result {
                    guard case .array(let have) = existing, case .array(let more) = pair.value else {
                        throw TuyaOpenAPIError.malformed("device list")
                    }
                    merged[TuyaOpenAPIKeys.result] = .array(have + more)
                } else {
                    merged[pair.key] = pair.value
                }
            }
        }
        guard let list = merged[TuyaOpenAPIKeys.result]?.arrayValue else {
            throw TuyaOpenAPIError.tinytuya(TuyaOpenAPIErrorNumber.cloud, TuyaOpenAPIWire.noDeviceList, config: config)
        }
        return list
    }

    private func uid(forDevice deviceID: String) async throws -> String? {
        let reply = try await platform(TuyaOpenAPIPaths.device(deviceID))
        guard let body = reply, body.isSuccess else {
            let code = (reply?.isTruthy ?? false) ? OAJSON.pythonRepr(reply?[TuyaOpenAPIKeys.code] ?? .int(-1)) : "-1"
            let shown = (reply?.isTruthy ?? false)
                ? OAJSON.pythonRepr(reply?[TuyaOpenAPIKeys.msg] ?? .string(TuyaOpenAPIWire.unknownError))
                : OAJSON.pythonRepr(string: TuyaOpenAPIWire.noResponse)
            throw TuyaOpenAPIError.tinytuya(TuyaOpenAPIErrorNumber.cloud,
                                            "\(TuyaOpenAPIWire.cloudErrorPrefix)Code \(code): \(shown)",
                                            config: config, server: reply)
        }
        guard let uid = body.result?[TuyaOpenAPIKeys.uid] else { throw TuyaOpenAPIError.malformed("device uid") }
        guard uid.isTruthy else { return nil }
        return uid.stringValue ?? OAJSON.pythonRepr(uid)
    }

    private func rosterOfAllDevices() async throws -> [OAJSON] {
        var roster = try await listDevices(uid: nil)
        var uids: [String] = []
        for device in roster {
            if let uid = device[TuyaOpenAPIKeys.uid], !uids.contains(where: { $0 == (uid.stringValue ?? OAJSON.pythonRepr(uid)) }) {
                uids.append(uid.stringValue ?? OAJSON.pythonRepr(uid))
            }
        }
        for uid in uids { mergeDevices(into: &roster, from: try await listDevices(uid: uid)) }
        return roster
    }

    /// One paged listing (`_get_all_devices`). A reply that is not a roster is
    /// thrown unchanged as a raw failure, never read as an empty list.
    private func listDevices(uid: String?) async throws -> [OAJSON] {
        var query: [String: String]
        let path: String
        if let uid = uid {
            query = [TuyaOpenAPIPaths.pageSizeParam: String(config.userDevicesPageSize),
                     TuyaOpenAPIPaths.sourceTypeParam: TuyaOpenAPIPaths.sourceTypeUser,
                     TuyaOpenAPIPaths.sourceIDParam: uid]
            path = TuyaOpenAPIPaths.rosterUserDevices
        } else {
            query = [TuyaOpenAPIPaths.sizeParam: String(config.allDevicesPageSize)]
            path = TuyaOpenAPIPaths.rosterAllDevices
        }
        var devices: [OAJSON] = []
        var hasMore = true
        var pages = 0
        while hasMore && pages < config.maxPages {
            let reply = try await cloudrequest(path, query: .params(query))
            pages += 1
            hasMore = false
            guard let page = reply.result else {
                throw TuyaOpenAPIError.raw(reply)
            }
            guard let object = page.objectValue else { throw TuyaOpenAPIError.malformed("device page") }
            let hasList = object.contains(TuyaOpenAPIKeys.list) && !object.contains(TuyaOpenAPIKeys.devices)
            let source = object[hasList ? TuyaOpenAPIKeys.list : TuyaOpenAPIKeys.devices]
            if let source = source {
                guard let items = source.arrayValue else { throw TuyaOpenAPIError.malformed("device page") }
                devices += items
            }
            if let key = object[TuyaOpenAPIPaths.lastRowKeyParam] {
                query[TuyaOpenAPIPaths.lastRowKeyParam] = key.stringValue ?? OAJSON.pythonRepr(key)
            }
            if let more = object[TuyaOpenAPIKeys.hasMore] { hasMore = more.isTruthy }
        }
        return devices
    }

    /// `_update_device_list`: add unseen devices, fill keys that are missing or empty.
    private func mergeDevices(into base: inout [OAJSON], from extra: [OAJSON]) {
        for incoming in extra {
            guard let new = incoming.objectValue, let newID = new[TuyaOpenAPIKeys.id], newID.isTruthy else { continue }
            var found = false
            for index in base.indices {
                guard var existing = base[index].objectValue, let existingID = existing[TuyaOpenAPIKeys.id], existingID == newID else { continue }
                found = true
                for pair in new.pairs where !(existing[pair.key]?.isTruthy ?? false) { existing[pair.key] = pair.value }
                base[index] = .object(existing)
            }
            if !found { base.append(incoming) }
        }
    }

    // MARK: - Filtering

    private func factoryInfos(for ids: [String]) async throws -> [String: OAObject] {
        var infos: [String: OAObject] = [:]
        var remaining = ids[...]
        while !remaining.isEmpty {
            let batch = Array(remaining.prefix(config.factoryInfoBatchSize))
            remaining = remaining.dropFirst(batch.count)
            guard let reply = try await platform(TuyaOpenAPIPaths.factoryInfos(batch)) else { throw TuyaOpenAPIError.noResponse }
            guard let list = reply.result?.arrayValue else { continue }
            for item in list {
                guard var info = item.objectValue, let id = info[TuyaOpenAPIKeys.id] else { continue }
                info[TuyaOpenAPIKeys.id] = nil
                infos[id.stringValue ?? OAJSON.pythonRepr(id)] = info
            }
        }
        return infos
    }

    /// `filter_devices` with no `ip_list`: a stable entry per cloud device.
    private func filterDevices(_ devices: [OAJSON]) async throws -> [OAObject] {
        var ids: [String] = []
        for device in devices {
            guard let id = device[TuyaOpenAPIKeys.id] else { throw TuyaOpenAPIError.malformed("device id") }
            ids.append(id.stringValue ?? OAJSON.pythonRepr(id))
        }
        let infos = try await factoryInfos(for: ids)
        let imagesHost = TuyaOpenAPIWire.scheme + TuyaOpenAPIPaths.imagesHostPrefix
            + (host.split(separator: ".", maxSplits: 1).dropFirst().first.map(String.init) ?? "") + "/"
        return devices.enumerated().compactMap { offset, device in
            guard let source = device.objectValue else { return nil }
            var item = OAObject()
            if case .string(let name)? = source[TuyaOpenAPIKeys.name] {
                item[TuyaOpenAPIKeys.name] = .string(name.trimmingCharacters(in: .whitespacesAndNewlines))
            } else {
                item[TuyaOpenAPIKeys.name] = source[TuyaOpenAPIKeys.name] ?? .string("")
            }
            item[TuyaOpenAPIKeys.id] = source[TuyaOpenAPIKeys.id]
            item[TuyaOpenAPIKeys.key] = source[TuyaOpenAPIKeys.localKey] ?? .string("")
            item[TuyaOpenAPIKeys.mac] = source[TuyaOpenAPIKeys.mac] ?? .string("")
            for field in config.factoryInfoFields {
                if let value = infos[ids[offset]]?[field] { item[field] = value }
            }
            for field in config.rosterFields {
                guard let value = source[field] else { continue }
                if field == TuyaOpenAPIPaths.iconField, let path = value.stringValue {
                    item[field] = .string(imagesHost + path)
                } else {
                    item[field] = value
                }
            }
            if let gateway = source[TuyaOpenAPIKeys.gatewayID] { item[TuyaOpenAPIKeys.gatewayID] = gateway }
            return item
        }
    }
}
