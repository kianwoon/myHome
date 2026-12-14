import SwiftUI

/// Home tab: on the iPhone the wallpaper with `PhoneHomeContent` (docs/ios27-option-a); the iPad has
/// its own arrangement (`PadHomeContent`, from docs/glow-mockup/iPadHome.dc.html) inside the
/// sidebar shell, over a halo of the brightest lit light.
struct HomeView: View {
    @ObservedObject var context: HomeContext
    @ObservedObject var scenes: SceneStore
    @ObservedObject var runs: SceneRunModel
    let layout: HomeLayout
    let onAccounts: () -> Void
    /// Opens the Voice section (the iPad's voice card).
    var onOpenVoice: () -> Void = {}
    /// The voice model the iPad's voice card records through (shared with the Voice screen).
    var voice: VoiceModel?
    /// The My Room button's model and what its tap does; nil model = no button.
    var myRoom: MyRoomModel?
    var onMyRoom: () -> Void = {}
    /// The scene just added from the "New scene" card, open in the editor sheet.
    @State private var newSceneID: UUID?
    @Environment(\.horizontalSizeClass) private var sizeClass

    private var compact: Bool { sizeClass != .regular }

    var body: some View {
        NavigationStack {
            ScrollView {
                if compact {
                    PhoneHomeContent(context: context, scenes: scenes, runs: runs, layout: layout,
                                     onAccounts: onAccounts, onNewScene: addScene, myRoom: myRoom, onMyRoom: onMyRoom)
                } else {
                    PadHomeContent(context: context, scenes: scenes, runs: runs, layout: layout,
                                   onNewScene: addScene, onOpenVoice: onOpenVoice, voice: voice,
                                   myRoom: myRoom, onMyRoom: onMyRoom)
                }
            }
            // Leaving the Home screen stops a scan in progress.
            .onDisappear { myRoom?.cancel() }
            // The iPhone's boards show the bare wallpaper; the iPad keeps the halo of the lit light.
            .background { AmbientHalo(colour: compact ? nil : context.haloColour, pad: !compact) }
            .refreshable { await context.refresh(userInitiated: true) }
            // The iPad's room cards open the room.
            .navigationDestination(for: String.self) { id in
                RoomDetailView(context: context, roomID: id, layout: layout)
            }
            // The header stands in for the navigation bar's title; on the iPad the Accounts button is
            // the sidebar's.
            .navigationTitle("")
            .toolbar(.hidden, for: .navigationBar)
            .sheet(isPresented: newSceneBinding) {
                if let id = newSceneID {
                    NavigationStack {
                        SceneEditorView(sceneID: id, scenes: scenes, runs: runs, context: context)
                            .toolbar {
                                ToolbarItem(placement: .confirmationAction) {
                                    Button("accounts.done") { newSceneID = nil }
                                }
                            }
                    }
                }
            }
        }
        .fontDesign(GlowTheme.fontDesign)
    }

    /// The "New scene" card: adds an empty scene and opens it in the editor.
    private func addScene() {
        let scene = scenes.makeNewScene()
        scenes.add(scene)
        newSceneID = scene.id
    }

    private var newSceneBinding: Binding<Bool> {
        Binding(get: { newSceneID != nil }, set: { if !$0 { newSceneID = nil } })
    }
}
