import Foundation
import TuyaCloud

/// list, setroom, rename: the commands that read or edit the roster alone
/// (bridge.py handle_list :756, handle_setroom :716, handle_rename :658).
extension NativeBridge {
    /// The app's view of the persisted roster: every field the UI reads,
    /// including capability metadata.
    func handleList() -> TuyaJSONObject {
        let devices = entries().map { entry -> TuyaJSON in
            let raw = entry.raw
            return .pairs([
                ("id", raw["id"] ?? .null),
                ("name", raw["name"] ?? .null),
                ("ip", raw["ip"] ?? .string("")),
                ("version", raw["version"] ?? .null),
                ("category", raw["category"] ?? .null),
                ("group", raw["group"] ?? .null),
                ("room", raw["room"] ?? .null),
                ("online", .bool(raw["ip"]?.isTruthy ?? false)),
                ("spec", raw["spec"] ?? .null),
                ("codes", raw["codes"] ?? .null)
            ])
        }
        return Reply.ok([("devices", .array(devices))])
    }

    /// Moves a Tuya device upstream first (the account owns its room, so the iPhone and iPad see the
    /// move and the next cloudsync does not undo it), then mirrors the room into the roster. For any
    /// other roster device, or with no signed-in account, the room is the roster's own free text and
    /// empty clears it.
    func handleSetRoom(_ request: TuyaJSONObject) async -> TuyaJSONObject {
        guard let id = request.string("id"), !id.isEmpty else { return Reply.failure(texts(.missingDeviceId)) }
        guard let room = request.string("room") else { return Reply.failure(texts(.missingRoom)) }
        let stripped = room.trimmingCharacters(in: .whitespacesAndNewlines)
        let limit = config.bridge.roomMaxLength
        if stripped.isEmpty && !room.isEmpty { return Reply.failure(texts.format(.roomEmptyRejected, limit)) }
        if stripped.count > limit { return Reply.failure(texts.format(.roomLength, limit)) }
        guard let device = entry(id) else { return Reply.failure(texts(.unknownDevice)) }
        if device.isCloudListed, appAPI.isSessionReady, let refusal = await moveUpstream(id: id, room: stripped) {
            return refusal
        }
        do {
            try roster.update { list in
                for index in list.indices {
                    guard case .object(var object) = list[index], object["id"]?.stringValue == id else { continue }
                    object["room"] = stripped.isEmpty ? nil : .string(stripped)
                    list[index] = .object(object)
                }
            }
        } catch {
            return writeFailure(error)
        }
        return Reply.ok([("id", .string(id)), ("room", .string(stripped))])
    }

    /// Moves a device into the account's room of that name; nil when it moved, else the failure reply.
    /// The app API has no known way to take a device out of every room (docs/tuya-room-move.md).
    private func moveUpstream(id: String, room name: String) async -> TuyaJSONObject? {
        guard !name.isEmpty else { return Reply.failure(texts(.cloudRoomRequired)) }
        guard let account = await appAPI.account() else { return Reply.failure(texts(.cloudRoomFailed)) }
        do {
            guard let room = try await account.rooms().first(where: { $0.name == name }) else {
                return Reply.failure(texts(.cloudRoomUnknown))
            }
            try await account.moveDevice(deviceId: id, toRoom: room.id)
            return nil
        } catch {
            return Reply.failure(texts(.cloudRoomFailed))
        }
    }

    /// Renames upstream first (the cloud owns names), then mirrors the accepted
    /// name into the roster so the next cloudsync does not undo it.
    func handleRename(_ request: TuyaJSONObject) async -> TuyaJSONObject {
        guard let id = request.string("id"), !id.isEmpty else { return Reply.failure(texts(.missingDeviceId)) }
        guard let raw = request.string("name") else { return Reply.failure(texts(.missingName)) }
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let limit = config.bridge.nameMaxLength
        if name.isEmpty || name.count > limit { return Reply.failure(texts.format(.nameLength, limit)) }
        guard entry(id) != nil else { return Reply.failure(texts(.unknownDevice)) }
        let outcome: RemoteOutcome<Void> = await remote(
            iot: { await self.iotRename($0, id: id, name: name) },
            appAPI: { try await $0.renameDevice(deviceId: id, name: name) })
        if case .failed(let failure) = outcome {
            // An exception (no usable IoT Core credentials, or the HTTP layer raised)
            // reads as a cloud request failure; any other miss is the rename's own.
            switch failure.cause {
            case .noIoT(let detail): return cloudFailureReply(detail)
            case .iot(let iot):
                if case .exception(let detail) = iot.kind { return cloudFailureReply(detail, hint: failure.hint) }
            case .appAPI: break
            }
            return Reply.failure(texts(.cloudRenameFailed), hint: failure.hint)
        }
        do {
            try roster.merge(id: id, fields: ["name": .string(name)])
        } catch {
            return writeFailure(error)
        }
        return Reply.ok([("name", .string(name))])
    }

    /// `devices write failed: <error type>` (never the path or the content).
    func writeFailure(_ error: Error) -> TuyaJSONObject {
        Reply.failure(texts(.devicesWriteFailed) + String(describing: type(of: error)))
    }
}
