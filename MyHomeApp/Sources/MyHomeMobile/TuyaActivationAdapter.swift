import Foundation
import TuyaBLE
import TuyaCloud

/// Adapts the app's Tuya cloud service to what the Bluetooth activation needs. Errors pass through
/// as `TuyaCloudError` (a code only), which is safe to log and show.
struct TuyaActivationAdapter: TuyaBLEActivationCloud {
    let service: TuyaActivationService
    let api: TuyaActivationAPIConfig

    func apiLabel(_ call: TuyaBLEActivationCall) -> String {
        switch call {
        case .createToken: return "\(api.tokenAction) \(api.tokenVersion)"
        case .authKey: return "\(api.authKeyAction) \(api.authKeyVersion)"
        case .activate: return "\(api.activateAction) \(api.activateVersion)"
        case .saveMeta: return "\(api.metaAction) \(api.metaVersion)"
        case .fetchDevice: return "\(api.deviceAction) \(api.deviceVersion)"
        case .remove: return "\(api.removeAction) \(api.removeVersion)"
        case .resetKey: return "\(api.resetKeyAction ?? "unconfigured") \(api.resetKeyVersion ?? "")"
        case .bindStatus: return "\(api.bindStatusAction ?? "unconfigured") \(api.bindStatusVersion ?? "")"
        }
    }

    func resetKey(uuid: String, mac: String, encryptedValue: String) async throws -> TuyaBLEActivationAuthKey {
        let pair = try await service.activationResetKey(uuid: uuid, mac: mac, encryptedValue: encryptedValue, api: api)
        return TuyaBLEActivationAuthKey(keyHex: pair.key, ivHex: pair.iv)
    }

    func bindStatus(uuid: String, mac: String, encryptValue: String) async throws -> Bool? {
        try await service.activationBindStatus(uuid: uuid, mac: mac, encryptValue: encryptValue, api: api)
    }

    func createToken(homeID: String, timeZone: String) async throws -> String {
        try await service.activationToken(homeId: homeID, timeZone: timeZone, api: api)
    }

    func authKey(uuid: String) async throws -> TuyaBLEActivationAuthKey {
        let pair = try await service.activationAuthKey(uuid: uuid, api: api)
        return TuyaBLEActivationAuthKey(keyHex: pair.key, ivHex: pair.iv)
    }

    func activate(_ request: TuyaBLEActivateRequest) async throws -> TuyaBLEActivateResult {
        let fields: [(key: String, value: TuyaJSON)] = request.fields.map { field in
            switch field.value {
            case .string(let text): return (field.key, .string(text))
            case .int(let number): return (field.key, .int(number))
            }
        }
        let result = try await service.activationActivate(fields: fields, api: api)
        return TuyaBLEActivateResult(devID: result.devId, localKey: result.localKey, secKey: result.secKey,
                                     resultCode: result.resultCode, relyCloud: result.relyCloud,
                                     errorCode: result.errorCode, fields: result.fields)
    }

    func saveMeta(devID: String) async throws {
        try await service.activationSaveMeta(devId: devID, api: api)
    }

    func fetchDevice(devID: String) async throws -> TuyaBLEFetchedDevice {
        let keys = try await service.activationDeviceKeys(devId: devID, api: api)
        return TuyaBLEFetchedDevice(localKey: keys.localKey, secKey: keys.secKey)
    }

    func remove(devID: String) async throws {
        try await service.activationRemove(devId: devID, api: api)
    }
}

/// Keychain storage of the keys a new device was given, in the same items the Bluetooth route reads
/// (one secKey item per device, listed in the index), so Bluetooth works at once after activation and
/// after a relaunch. The local key is stored next to it.
final class KeychainActivationKeyStore: TuyaBLEActivationKeyStore, @unchecked Sendable {
    private let store: SecretStore

    init(store: SecretStore) { self.store = store }

    func store(devID: String, localKey: String, secKey: String) throws {
        guard secKey.utf8.count == TuyaBLECredentials.secKeyLength else { throw TuyaBLEError.invalidValue("secKey") }
        guard store.write(Data(secKey.utf8), for: TuyaBLERoute.secKeyItemPrefix + devID),
              store.write(Data(localKey.utf8), for: TuyaBLERoute.localKeyItemPrefix + devID) else {
            throw TuyaBLEError.invalidValue("keychain")
        }
        var ids = (store.read(TuyaBLERoute.secKeyIndexKey)).flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
        if !ids.contains(devID) { ids.append(devID) }
        guard let data = try? JSONEncoder().encode(ids), store.write(data, for: TuyaBLERoute.secKeyIndexKey) else {
            throw TuyaBLEError.invalidValue("keychain index")
        }
    }

    func discard(devID: String) {
        store.remove(TuyaBLERoute.secKeyItemPrefix + devID)
        store.remove(TuyaBLERoute.localKeyItemPrefix + devID)
        var ids = (store.read(TuyaBLERoute.secKeyIndexKey)).flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
        ids.removeAll { $0 == devID }
        if let data = try? JSONEncoder().encode(ids) { store.write(data, for: TuyaBLERoute.secKeyIndexKey) }
    }
}
