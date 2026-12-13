import Foundation

/// A read-only probe of who the Tuya cloud thinks owns a nearby device: the bind-status call and
/// the reset-key call, with nothing sent to the device. Run on a device the account owns and on an
/// unknown one, it tells "the cloud refuses this app identity" from "the device belongs elsewhere".
/// The reset key and IV the cloud may hand back are secrets: they are dropped at once, never
/// returned, logged or shown; only whether the cloud granted them is reported.
public struct TuyaBLEOwnershipCheck: Equatable, Sendable {
    /// What one cloud call answered. `refused` carries the error's description (codes only).
    public enum Answer: Equatable, Sendable {
        case bound, unbound, granted, notConfigured
        case refused(String)
    }

    public let bindStatus: Answer
    public let resetKey: Answer

    public init(bindStatus: Answer, resetKey: Answer) {
        self.bindStatus = bindStatus
        self.resetKey = resetKey
    }

    /// Runs both calls for the device with this advert uuid and FD50 product bytes.
    public static func run(cloud: TuyaBLEActivationCloud, uuid: String, productIDRaw: [UInt8]) async -> TuyaBLEOwnershipCheck {
        let productHex = TuyaBLEActivationFrames.hex(productIDRaw).uppercased()
        let bind: Answer
        do {
            switch try await cloud.bindStatus(uuid: uuid, mac: TuyaBLEActivator.noMac, encryptValue: productHex) {
            case .some(true): bind = .bound
            case .some(false): bind = .unbound
            case .none: bind = .notConfigured
            }
        } catch {
            bind = .refused(String(describing: error))
        }
        let reset: Answer
        do {
            _ = try await cloud.resetKey(uuid: uuid, mac: TuyaBLEActivator.noMac, encryptedValue: productHex)
            reset = .granted
        } catch {
            reset = .refused(String(describing: error))
        }
        return TuyaBLEOwnershipCheck(bindStatus: bind, resetKey: reset)
    }
}
