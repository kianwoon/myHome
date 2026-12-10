import AppIntents

/// The phrases Siri and Shortcuts understand. Every phrase carries the app
/// name; the on/off ones also name a target (a device, light group or room).
/// The localized phrase text lives in AppShortcuts.xcstrings.
struct MyHomeShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AskMyHomeIntent(),
            phrases: [
                "Ask \(.applicationName)",
                "Talk to \(.applicationName)",
                "Hey \(.applicationName)"],
            shortTitle: "intent.shortcut.ask",
            systemImageName: "mic")
        AppShortcut(
            intent: SetPowerIntent(on: true),
            phrases: [
                "Turn on \(\.$target) with \(.applicationName)",
                "Switch on \(\.$target) in \(.applicationName)"],
            shortTitle: "intent.shortcut.on",
            systemImageName: "power")
        AppShortcut(
            intent: SetPowerIntent(on: false),
            phrases: [
                "Turn off \(\.$target) with \(.applicationName)",
                "Switch off \(\.$target) in \(.applicationName)"],
            shortTitle: "intent.shortcut.off",
            systemImageName: "power.dotted")
        AppShortcut(
            intent: RunSceneIntent(),
            phrases: [
                "Run \(\.$scene) in \(.applicationName)",
                "Start \(\.$scene) with \(.applicationName)"],
            shortTitle: "intent.shortcut.scene",
            systemImageName: "sparkles")
    }
}
