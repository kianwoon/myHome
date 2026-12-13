import BriturnBLE
import Combine
import Foundation

extension BriturnModel {
    /// Briturn is signed in, the plist has a `briturnAdd` section and Bluetooth is wired: "Add..." can be offered.
    var canAddLights: Bool {
        guard settings?.briturnAdd != nil, client != nil, ble != nil, case .signedIn = phase else { return false }
        return true
    }
}

/// The Briturn (LEDnetWF) lights heard now that are not one of the account's lights, for the nearby screen.
@MainActor
final class BriturnNearbyModel: ObservableObject {
    @Published private(set) var lights: [BLELight] = []
    private var subscription: AnyCancellable?

    /// Follows the Bluetooth route while the screen is up; empty when adding is not available.
    func bind(_ briturn: BriturnModel) {
        guard briturn.canAddLights, let route = briturn.ble else {
            subscription = nil
            lights = []
            return
        }
        lights = route.unclaimedLights
        subscription = route.manager.advertTick
            .receive(on: RunLoop.main)
            .sink { [weak self, weak route] in
                guard let self, let route else { return }
                let current = route.unclaimedLights
                if current != self.lights { self.lights = current }
            }
    }
}
