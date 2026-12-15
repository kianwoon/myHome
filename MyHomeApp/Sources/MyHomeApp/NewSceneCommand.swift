import SwiftUI

/// Hands the Scenes page's add-scene action to the File menu.
/// Published with `.focusedSceneValue` by `ScenesSettingsView` while it is showing in the window,
/// so the menu item is disabled whenever the Scenes page is not on screen.
private struct AddSceneActionKey: FocusedValueKey {
    typealias Value = () -> Void
}

extension FocusedValues {
    var addSceneAction: (() -> Void)? {
        get { self[AddSceneActionKey.self] }
        set { self[AddSceneActionKey.self] = newValue }
    }
}

/// File ▸ New Scene (⌘N), in the standard New item slot.
struct NewSceneCommands: Commands {
    @FocusedValue(\.addSceneAction) private var addScene

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Scene") { addScene?() }
                .keyboardShortcut("n", modifiers: .command)
                .disabled(addScene == nil)
        }
    }
}
