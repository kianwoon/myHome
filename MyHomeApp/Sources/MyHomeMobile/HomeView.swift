import SwiftUI

/// Home: one section group per connected account. Tuya rooms appear only
/// while the Tuya session is signed in, Briturn lights only while Briturn is.
struct HomeView: View {
    @ObservedObject var session: SessionModel
    @ObservedObject var briturn: BriturnModel
    let onAccounts: () -> Void
    /// Present while Tuya is connected; created and dropped with that state.
    @State private var tuya: HomeModel?

    var body: some View {
        NavigationStack {
            List {
                BriturnSection(model: briturn)
                if let tuya = tuya {
                    TuyaSections(model: tuya, session: session)
                }
            }
            .navigationTitle("home.title")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: onAccounts) {
                        Label("home.accounts", systemImage: "person.crop.circle")
                    }
                }
            }
            .refreshable {
                async let tuyaDone: Void = tuya?.refresh() ?? ()
                async let lights: Void = briturn.refresh()
                _ = await (tuyaDone, lights)
            }
            .task(id: isTuyaConnected) {
                guard isTuyaConnected, let service = session.service, let settings = session.settings else {
                    tuya = nil
                    return
                }
                let model = tuya ?? HomeModel(
                    service: service, settings: settings,
                    onSessionExpired: { session.sessionExpired() },
                    onSessionUsed: { await session.persistSession() })
                tuya = model
                await model.refresh()
            }
        }
    }

    private var isTuyaConnected: Bool {
        if case .signedIn = session.phase { return true }
        return false
    }
}

/// The Tuya device rooms.
struct TuyaSections: View {
    @ObservedObject var model: HomeModel
    @ObservedObject var session: SessionModel

    var body: some View {
        if model.loading && model.groups.isEmpty {
            Section { ProgressView() }
        }
        if let errorCode = model.errorCode {
            Section { Text(errorCode).foregroundStyle(.red) }
        }
        ForEach(model.groups) { group in
            Section(group.room ?? "Other") {
                ForEach(group.rows) { row in
                    NavigationLink {
                        DeviceView(model: DeviceModel(
                            row: row, service: model.service, settings: model.settings,
                            onSessionExpired: { session.sessionExpired() },
                            onSessionUsed: { await session.persistSession() }))
                    } label: {
                        DeviceRowView(row: row)
                    }
                }
            }
        }
    }
}

struct DeviceRowView: View {
    let row: DeviceRow

    var body: some View {
        HStack {
            Text(row.device.name)
            Spacer()
            if let online = row.online {
                Image(systemName: online ? "circle.fill" : "circle")
                    .foregroundStyle(online ? .green : .secondary)
                    .accessibilityLabel(online ? "Online" : "Offline")
            }
        }
    }
}
