import BriturnCloud
import Foundation

/// The Briturn section of the same bundled plist. A problem here only
/// disables the Briturn section; it never blocks the Tuya side.
extension AppConfig {
    /// Dictionary key in the plist that holds the Briturn values.
    static let briturnKey = "briturn"

    static func loadBriturn(bundle: Bundle = .main) -> Result<BriturnCloudConfig, Failure> {
        guard let url = bundle.url(forResource: resourceName, withExtension: resourceExtension),
              let data = try? Data(contentsOf: url) else {
            return .failure(.missing)
        }
        do {
            return .success(try BriturnCloudConfig.decode(plist: data, key: briturnKey))
        } catch BriturnCloudError.notConfigured(let key) {
            return .failure(.invalid(key))
        } catch {
            return .failure(.invalid("document"))
        }
    }
}
