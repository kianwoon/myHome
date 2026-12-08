import SwiftUI
import TuyaCloud

@main
struct MyHomeMobileApp: App {
    @StateObject private var session = SessionModel(
        configResult: AppConfig.load(),
        store: KeychainStore(),
        factory: { config, credentials in try TuyaCloudClient(config: config, credentials: credentials) })

    var body: some Scene {
        WindowGroup {
            RootView(session: session)
        }
    }
}

struct RootView: View {
    @ObservedObject var session: SessionModel

    var body: some View {
        switch session.phase {
        case .configProblem(let failure):
            ConfigMissingView(failure: failure)
        case .restoring:
            ProgressView().task { await session.restore() }
        case .signedOut:
            SignInView(session: session)
        case .signedIn:
            if let service = session.service, let settings = session.settings {
                HomeView(model: HomeModel(
                    service: service, settings: settings,
                    onSessionExpired: { session.sessionExpired() },
                    onSessionUsed: { await session.persistSession() }),
                         session: session)
            }
        }
    }
}
