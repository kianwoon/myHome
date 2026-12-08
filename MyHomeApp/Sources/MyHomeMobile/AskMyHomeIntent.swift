import AppIntents
import Foundation

/// "Ask MyHome ...": runs the home agent headless and says its short answer.
struct AskMyHomeIntent: AppIntent {
    static var title: LocalizedStringResource = "intent.ask.title"
    static var description = IntentDescription("intent.ask.description")
    static var openAppWhenRun = false

    @Parameter(title: "intent.ask.request", requestValueDialog: IntentDialog("intent.ask.prompt"))
    var request: String

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let services = HomeServices.shared
        await services.prepareForRequest()
        do {
            let reply = try await services.makeRunner().run(request)
            return .result(dialog: IntentDialog(stringLiteral: reply.spokenText))
        } catch {
            // Said aloud as-is: the Settings hint is on the Voice tab, so the wording stays short.
            return .result(dialog: IntentDialog(stringLiteral: AgentErrorText.message(for: error).text))
        }
    }
}
