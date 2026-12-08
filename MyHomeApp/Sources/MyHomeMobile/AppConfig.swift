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

    /// Everything the plist configures: the cloud client and the app's own knobs.
    struct Loaded {
        let cloud: TuyaCloudConfig
        let settings: AppSettings
    }

    static func load(bundle: Bundle = .main) -> Result<Loaded, Failure> {
        guard let url = bundle.url(forResource: resourceName, withExtension: resourceExtension),
              let data = try? Data(contentsOf: url) else {
            return .failure(.missing)
        }
        do {
            // TuyaCloudConfig ignores keys it does not know, so the app's own
            // settings are decoded separately from the same plist.
            var cloud = try TuyaCloudConfig.decode(plist: data)
            // Device names, schema names and enum labels follow the phone's language.
            cloud.language = Locale.Language.reader.languageCode?.identifier
            return .success(Loaded(
                cloud: cloud,
                settings: try AppSettings.decode(plist: data)))
        } catch let error as TuyaCloudError {
            return .failure(.invalid(error.code))
        } catch let failure as Failure {
            return .failure(failure)
        } catch {
            return .failure(.invalid("document"))
        }
    }
}
