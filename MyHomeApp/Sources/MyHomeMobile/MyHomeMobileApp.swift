import SwiftUI
import TuyaCloud

@main
struct MyHomeMobileApp: App {
    @StateObject private var session = SessionModel(
        configResult: AppConfig.load(),
        store: KeychainStore(),
        factory: { config, credentials in try TuyaCloudClient(config: config, credentials: credentials) })

    @StateObject private var briturn = BriturnModel(
        configResult: AppConfig.loadBriturn(),
        settings: try? AppConfig.load().get().settings)

    var body: some Scene {
        WindowGroup {
            RootView(session: session, briturn: briturn)
        }
    }
}

struct RootView: View {
    @ObservedObject var session: SessionModel
    @ObservedObject var briturn: BriturnModel

    /// True while the user asked for the accounts screen from Home.
    @State private var showAccounts = false

    var body: some View {
        if case .configProblem(let failure) = session.phase {
            ConfigMissingView(failure: failure)
        } else if isRestoring {
            ProgressView().task {
                async let tuya: Void = session.restore()
                async let lights: Void = briturn.start()
                _ = await (tuya, lights)
            }
        } else if anyConnected && !showAccounts {
            MainTabView(session: session, briturn: briturn, onAccounts: { showAccounts = true })
        } else {
            AccountsView(session: session, briturn: briturn,
                         onDone: anyConnected ? { showAccounts = false } : nil)
        }
    }

    private var isRestoring: Bool {
        if case .restoring = session.phase { return true }
        if case .restoring = briturn.phase { return true }
        return false
    }

    private var anyConnected: Bool { isTuyaConnected || isBriturnConnected }

    private var isTuyaConnected: Bool {
        if case .signedIn = session.phase { return true }
        return false
    }

    private var isBriturnConnected: Bool {
        if case .signedIn = briturn.phase { return true }
        return false
    }
}
