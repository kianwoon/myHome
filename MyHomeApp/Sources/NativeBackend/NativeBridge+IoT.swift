import Foundation
import TuyaCloud
import TuyaOpenAPI

/// The IoT Core half of each cloud call: the `primary()` closures bridge.py
/// hands to `_remote_call` (status :417, set :467, rename :658, cloudstatus
/// :3047, specs :2945). Each returns the same value type as its App API
/// counterpart so the dispatcher can swap one for the other.
extension NativeBridge {
    /// Spec and code map of one device, as stored in the roster.
    typealias FetchedSpec = (spec: TuyaJSON, codes: TuyaJSON)

    /// A failed attempt whose reply was fetched but not usable.
    private func unusable<Value>() -> IoTAttempt<Value> { .failure(IoTFailure.unusable) }

    // MARK: - status

    /// `getstatus`, shaped like a local reply: the live code -> value points,
    /// re-keyed by dp id through the device's `codes` map (a device without one
    /// keeps the cloud's own codes).
    func iotStatus(_ client: TuyaOpenAPIClient, id: String, codes: TuyaJSONObject?) async -> IoTAttempt<TuyaJSONObject> {
        let reply: OAJSON
        do { reply = try await client.getstatus(id) } catch { return iotFailure(error, wrapped: true) }
        let body = reply.objectValue?["result"] ?? reply
        var points = TuyaJSONObject()
        switch body {
        case .array(let items):
            // Live iot-03 status replies carry a list of {code, value} points.
            for item in items {
                guard let code = item["code"]?.stringValue, !code.isEmpty else { continue }
                points[code] = IoTJSON.tuya(item["value"] ?? .null)
            }
        case .object(let object):
            points = IoTJSON.tuyaObject(object)
        default:
            return unusable()
        }
        guard let codes = codes, !codes.isEmpty else { return .value(points) }
        var dps = TuyaJSONObject()
        for member in points.members {
            dps[codes[member.key]?.scalarText ?? member.key] = member.value
        }
        return .value(dps)
    }

    // MARK: - set

    /// `sendcommand` with the mapped codes. The value is the dps the cloud
    /// echoed back, when it did.
    func iotSet(_ client: TuyaOpenAPIClient, id: String,
                commands: [(code: String, value: TuyaJSON)]) async -> IoTAttempt<TuyaJSONObject?> {
        do {
            let reply = try await client.sendCommands(id, commands.map { ($0.code, IoTJSON.oa($0.value)) })
            return .value(reply["dps"]?.objectValue.map(IoTJSON.tuyaObject))
        } catch {
            return iotFailure(error, wrapped: true)
        }
    }

    // MARK: - rename

    /// `PUT /v1.0/devices/{id}`; done only when `success` and `result` are both truthy.
    func iotRename(_ client: TuyaOpenAPIClient, id: String, name: String) async -> IoTAttempt<Void> {
        do {
            let reply = try await client.renameDevice(id, name: name)
            if client.renameSucceeded(reply) { return .value(()) }
            // The reply as it came: a failure body, or tinytuya's 909 dict for a non-JSON answer.
            return iotFailure(TuyaOpenAPIError(kind: .rawBody, body: reply))
        } catch {
            return iotFailure(error)
        }
    }

    // MARK: - cloudstatus

    /// One `getconnectstatus` per device; a device that fails is skipped, and no
    /// answer at all is a failure.
    func iotConnectStatus(_ client: TuyaOpenAPIClient, ids: [String]) async -> IoTAttempt<[String: Bool]> {
        var online: [String: Bool] = [:]
        var failure = IoTFailure.unusable
        for id in ids {
            do { online[id] = try await client.getconnectstatus(id) } catch {
                if (error as? TuyaOpenAPIError)?.kind == .transport { failure.isUnreached = true }
            }
        }
        return online.isEmpty ? .failure(failure) : .value(online)
    }

    // MARK: - specs

    /// The v1.1 specifications of each device; a device that fails or has no
    /// functions is skipped, and no spec at all is a failure.
    func iotSpecs(_ client: TuyaOpenAPIClient, ids: [String]) async -> IoTAttempt<[String: FetchedSpec]> {
        var fetched: [String: FetchedSpec] = [:]
        for id in ids {
            guard let found = try? await client.fetchSpec(id), !found.spec.isEmpty else { continue }
            fetched[id] = (IoTJSON.tuya(.object(found.spec)), IoTJSON.tuya(.object(found.codes)))
        }
        return fetched.isEmpty ? unusable() : .value(fetched)
    }
}
