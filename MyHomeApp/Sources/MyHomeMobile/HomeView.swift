import SwiftUI

struct HomeView: View {
    @StateObject var model: HomeModel
    @ObservedObject var session: SessionModel
    @ObservedObject var briturn: BriturnModel

    var body: some View {
        NavigationStack {
            List {
                BriturnSection(model: briturn)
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
            .overlay { if model.loading && model.groups.isEmpty { ProgressView() } }
            .navigationTitle("Home")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Sign out", role: .destructive) { session.signOut() }
                }
            }
            .refreshable {
                async let tuya: Void = model.refresh()
                async let lights: Void = briturn.refresh()
                _ = await (tuya, lights)
            }
            .task { await model.refresh() }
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
