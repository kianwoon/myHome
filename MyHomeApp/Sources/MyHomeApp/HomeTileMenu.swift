// The right-click menu of a tile: move it to a room, open all its controls, and (for a speaker, the
// only item the details panel can remove) remove it from MyHome. Every action is the details panel's
// own store call: the room picker's setRoom / updateKEFSpeaker / updateCastSpeaker, and the speaker
// section's remove with its confirmation.
import SwiftUI
import MyHomeCore

extension View {
    func homeTileMenu(_ entry: HomeEntry, select: @escaping () -> Void) -> some View {
        modifier(HomeTileMenu(entry: entry, select: select))
    }
}

private struct HomeTileMenu: ViewModifier {
    @EnvironmentObject private var store: DeviceStore
    let entry: HomeEntry
    let select: () -> Void
    @State private var confirmRemove = false

    private var primary: Device? { entry.members.first }
    private var speaker: Device? { primary.flatMap { store.isKEF($0) || store.isCast($0) ? $0 : nil } }

    func body(content: Content) -> some View {
        content
            .contextMenu {
                Menu("Room") {
                    ForEach(HomeLayout.app.rooms(store.devices), id: \.self) { room in
                        Button { move(to: room) } label: {
                            if entry.room == room { Label(room, systemImage: "checkmark") } else { Text(room) }
                        }
                    }
                }
                Button("All Controls…", action: select)
                // A device that has gone quiet (S5) can leave the Home pages; it stays in Settings.
                if let device = primary, store.isPlainTuya(device), store.offersHideFromHome(device) {
                    Button(TuyaConnectionLabels.hideFromHome) { store.hideFromHome(device) }
                }
                if speaker != nil {
                    Divider()
                    Button("Remove…", role: .destructive) { confirmRemove = true }
                }
            }
            .confirmationDialog("Remove \(speaker?.name ?? store.title(for: entry))?", isPresented: $confirmRemove) {
                Button("Remove", role: .destructive) { remove() }
            } message: {
                Text("Only MyHome's local setup is deleted. The speaker is not reset or unpaired.")
            }
    }

    /// The inspector's room picker: speakers keep the room in MyHome's own record, the rest in the roster.
    private func move(to room: String) {
        if let device = speaker {
            if store.isKEF(device) {
                store.updateKEFSpeaker(id: device.id, room: room)
            } else {
                store.updateCastSpeaker(id: device.id, room: room)
            }
            return
        }
        let members = entry.members
        Task { await store.setRoom(members: members, room: room) }
    }

    private func remove() {
        guard let device = speaker else { return }
        if store.isKEF(device) {
            store.removeKEFSpeaker(id: device.id)
        } else {
            store.removeCastSpeaker(id: device.id)
        }
    }
}
