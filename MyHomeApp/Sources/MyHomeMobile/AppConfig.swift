import Foundation
import TuyaCloud

/// Loads the bundled, gitignored TuyaCloud.plist. Nothing is defaulted: a
/// missing or invalid file is reported, never papered over.
enum AppConfig {
    /// Resource name (without extension) of the bundled plist.
    static let resourceName = "TuyaCloud"
    static let resourceExtension = "plist"
    static var fileName: String { resourceName + "." + resourceExtension }

    enum Failure: Error, Equatable {
        /// The plist is not in the app bundle.
        case missing
        /// The plist is present but unusable; carries the TuyaCloudError code.
        case invalid(String)
    }

    static func load(bundle: Bundle = .main) -> Result<TuyaCloudConfig, Failure> {
        guard let url = bundle.url(forResource: resourceName, withExtension: resourceExtension),
              let data = try? Data(contentsOf: url) else {
            return .failure(.missing)
        }
        do {
            return .success(try TuyaCloudConfig.decode(plist: data))
        } catch let error as TuyaCloudError {
            return .failure(.invalid(error.code))
        } catch {
            return .failure(.invalid("document"))
        }
    }
}
