import Foundation
import NaturalLanguage
import SwiftUI
import Translation
import TuyaCloud

/// Translates datapoint names the Tuya schema ships in another language than the phone's (a
/// Chinese name for an English reader), on device with Apple's Translation framework.
///
/// Names are collected with `request` and translated in one batch per source language. The source
/// language is detected from the names themselves (`NLLanguageRecognizer` over all names of one
/// request, since two or three characters alone are unreliable), never assumed; both languages are
/// matched to the ones the framework supports. When the pair is installed the batch runs with no UI
/// (`TranslationSession(installedSource:)`); otherwise the names wait in `waiting` and the labels
/// keep the code fallback until the user taps `TranslateNamesRow`, which lets iOS ask to download
/// the language. Nothing prompts by itself. Results are cached in UserDefaults by source text and
/// target language.
@MainActor
final class DatapointNameTranslator: ObservableObject {
    /// Names of one source language that wait for a download the user can start.
    struct Waiting: Equatable {
        let language: Locale.Language
        var names: [String]
    }

    /// Schema name to its translation into `target`; the cache for this target language.
    @Published private(set) var translations: [String: String]
    /// Names that could not be translated yet (language not installed), by source language.
    @Published private(set) var waiting: [String: Waiting] = [:]

    /// The language names are translated into: the phone's, same as the label's readability gate.
    let target: Locale.Language
    private let defaults: UserDefaults
    /// Asked for since the last batch, with the language detected for the request they came in.
    private var wanted: [String: Locale.Language] = [:]
    /// Already tried this launch (or cached): not tried again automatically.
    private var settled: Set<String> = []
    private var batchScheduled = false

    /// UserDefaults key prefix (an identifier, not a tunable); the target language is appended.
    private static let defaultsKeyPrefix = "myhome.dpNameTranslations."

    init(target: Locale.Language = .reader, defaults: UserDefaults = .standard) {
        self.target = target
        self.defaults = defaults
        translations = defaults.dictionary(forKey: Self.defaultsKeyPrefix + target.maximalIdentifier) as? [String: String] ?? [:]
        settled = Set(translations.keys)
    }

    /// True while some of `names` wait for a language download the user can start.
    func isWaiting(for names: [String]) -> Bool {
        let all = Set(waiting.values.flatMap(\.names))
        return names.contains { all.contains($0) }
    }

    /// Asks for translations of `names` (the schema names of one device, one language). Cached
    /// and already tried names are skipped; the rest are batched with every other request made
    /// in the same turn.
    func request(_ names: [String]) {
        let fresh = names.filter { !settled.contains($0) && wanted[$0] == nil }
        guard !fresh.isEmpty, let source = Self.language(of: fresh) else { return }
        for name in fresh { wanted[name] = source }
        guard !batchScheduled else { return }
        batchScheduled = true
        Task {
            // Models are built in a loop: let the whole loop ask before one batch runs.
            await Task.yield()
            batchScheduled = false
            await translateWanted()
        }
    }

    /// Groups the wanted names by source language and translates each group whose pair is
    /// installed; a supported but not installed pair is offered for download.
    private func translateWanted() async {
        let batch = wanted
        wanted = [:]
        settled.formUnion(batch.keys)
        let supported = await LanguageAvailability().supportedLanguages
        guard let target = Self.match(target, in: supported) else { return }
        var groups: [String: Waiting] = [:]
        for (name, detected) in batch {
            guard let source = Self.match(detected, in: supported), source.languageCode != target.languageCode else { continue }
            groups[source.maximalIdentifier, default: Waiting(language: source, names: [])].names.append(name)
        }
        for (id, group) in groups {
            let names = group.names.sorted()
            switch await LanguageAvailability().status(from: group.language, to: target) {
            case .installed:
                if !(await translateInstalled(names, from: group.language, to: target)) { addWaiting(names, group.language, id) }
            case .supported:
                addWaiting(names, group.language, id)
            default:
                break
            }
        }
    }

    /// Translates with the installed pair, no UI. False when the session failed (for instance the
    /// language was removed meanwhile), so the names can be offered for download instead.
    private func translateInstalled(_ names: [String], from source: Locale.Language, to target: Locale.Language) async -> Bool {
        let session = TranslationSession(installedSource: source, target: target)
        do {
            store(try await session.translations(from: Self.requests(names)))
            return true
        } catch {
            return false
        }
    }

    // MARK: - User-initiated download

    /// The configuration for the system translation flow (which asks to download the language
    /// when it is missing) covering whichever of `names` are waiting, with the id `run` takes;
    /// nil when none is. Held by the row that the user tapped, never by the translator, so nothing
    /// can start the flow but a tap.
    func downloadRequest(for names: [String]) -> (configuration: TranslationSession.Configuration, id: String)? {
        let wantedNames = Set(names)
        guard let id = waiting.keys.sorted().first(where: { !wantedNames.isDisjoint(with: waiting[$0]?.names ?? []) }),
              let group = waiting[id] else { return nil }
        return (TranslationSession.Configuration(source: group.language, target: target), id)
    }

    /// Runs inside `.translationTask`: translates the waiting names of the language `id` names.
    func run(_ session: TranslationSession, id: String) async {
        guard let names = waiting[id]?.names, !names.isEmpty else { return }
        if let responses = try? await session.translations(from: Self.requests(names)) { store(responses) }
    }

    // MARK: - Results

    private func store(_ responses: [TranslationSession.Response]) {
        var next = translations
        for response in responses {
            let text = response.targetText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, text != response.sourceText else { continue }
            next[response.sourceText] = text
        }
        guard next != translations else { return }
        translations = next
        defaults.set(next, forKey: Self.defaultsKeyPrefix + target.maximalIdentifier)
        waiting = waiting.compactMapValues { group in
            let rest = group.names.filter { next[$0] == nil }
            return rest.isEmpty ? nil : Waiting(language: group.language, names: rest)
        }
    }

    private func addWaiting(_ names: [String], _ language: Locale.Language, _ id: String) {
        waiting[id] = Waiting(language: language, names: Array(Set(waiting[id]?.names ?? []).union(names)).sorted())
    }

    private static func requests(_ names: [String]) -> [TranslationSession.Request] {
        names.map { TranslationSession.Request(sourceText: $0, clientIdentifier: $0) }
    }

    /// The language the names are written in, detected over all of them; nil when undetermined.
    private static func language(of names: [String]) -> Locale.Language? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(names.joined(separator: "\n"))
        return recognizer.dominantLanguage.map { Locale.Language(identifier: $0.rawValue) }
    }

    /// The framework's own entry for `language`: same language code, and the same script when both
    /// have one (zh-Hans is not zh-Hant); nil when the framework does not support it.
    private static func match(_ language: Locale.Language, in supported: [Locale.Language]) -> Locale.Language? {
        let sameCode = supported.filter { $0.languageCode == language.languageCode }
        let script = language.maximalIdentifierScript
        return sameCode.first { $0.maximalIdentifierScript == script } ?? (script == nil ? sameCode.first : nil)
    }
}

/// The one-time, user-started "Translate control names" row. Shown only while some of this
/// device's control names wait for a language download; tapping it lets iOS ask to download the
/// language. The flow's configuration lives here, set only by the tap.
struct TranslateNamesRow: View {
    @ObservedObject var translator: DatapointNameTranslator
    /// This device's schema names that show as the code.
    let names: [String]
    @State private var configuration: TranslationSession.Configuration?
    @State private var sourceId: String?

    var body: some View {
        if translator.isWaiting(for: names) {
            GlowSection {
                Button(action: start) { Label("device.translate", systemImage: "translate") }
                    .translationTask(configuration) { session in
                        if let id = sourceId { await translator.run(session, id: id) }
                        configuration = nil
                        sourceId = nil
                    }
            }
        }
    }

    private func start() {
        guard configuration == nil, let request = translator.downloadRequest(for: names) else { return }
        sourceId = request.id
        configuration = request.configuration
    }
}
