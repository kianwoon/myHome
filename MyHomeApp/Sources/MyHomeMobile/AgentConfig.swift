import Foundation
import HomeAgent

/// The agent section of the same bundled plist (prompt, limits, presets). A
/// problem here only disables the assistant; the home screens are unaffected.
extension AppConfig {
    /// Dictionary key in the plist that holds the agent values.
    static let agentKey = "agent"

    static func loadAgent(bundle: Bundle = .main) -> Result<HomeAgentSettings, Failure> {
        guard let url = bundle.url(forResource: resourceName, withExtension: resourceExtension) else {
            return .failure(.missing)
        }
        do {
            return .success(try HomeAgentSettings(plistAt: url, agentKey: agentKey))
        } catch HomeAgentSettings.LoadError.missingConfiguration {
            return .failure(.missing)
        } catch {
            return .failure(.invalid(agentKey))
        }
    }
}
