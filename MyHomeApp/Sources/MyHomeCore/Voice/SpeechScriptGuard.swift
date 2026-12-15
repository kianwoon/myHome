// SCRIPT GUARD, ported from Pop (ShortClip.hasUnexpectedScript and
// QwenAsrEngine.scriptGuard). Qwen3-ASR in auto-detect mode reads English,
// Chinese and a mix of both, but a short clip can come back in a language the
// speaker never uses (Thai "อีกนอ" for "ignore"). Such a reading is decoded
// again with the voice locale's language forced; if that is still foreign or
// empty, the segment is dropped rather than acted on.
import Foundation

public enum SpeechScriptGuard {
    public enum Outcome: String, Sendable {
        /// The first reading was in an expected script.
        case kept
        /// The first reading was foreign; the forced re-decode replaced it.
        case forced
        /// Foreign, and the forced re-decode did not help (or had no language).
        case dropped
    }

    /// True when `text` has a letter outside every script in `expected` (ICU
    /// script names). Marks, digits and punctuation never count; an empty or
    /// unparseable list never fires.
    public static func hasUnexpectedScript(_ text: String, expected: [String]) -> Bool {
        let names = expected.map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && $0.allSatisfy { $0.isLetter || $0 == "_" } }
        guard !names.isEmpty else { return false }
        let allowed = names.map { "\\p{Script=\($0)}" }.joined()
        guard let regex = try? NSRegularExpression(pattern: "[\\p{L}&&[^\(allowed)]]") else { return false }
        return regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    /// The text to use for an auto-detected reading; "" means drop the segment.
    /// `redecode` decodes the same audio with the given language forced.
    public static func resolve(first: String, expected: [String], fallbackLanguage: String,
                               redecode: (String) -> String) -> (text: String, outcome: Outcome) {
        guard hasUnexpectedScript(first, expected: expected) else { return (first, .kept) }
        guard !fallbackLanguage.isEmpty else { return ("", .dropped) }
        let forced = redecode(fallbackLanguage).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !forced.isEmpty, !hasUnexpectedScript(forced, expected: expected) else { return ("", .dropped) }
        return (forced, .forced)
    }

    /// Runs `resolve` and logs a non-trivial outcome (lengths only, never the text).
    static func apply(first: String, expected: [String], fallbackLanguage: String, engine: String,
                      redecode: (String) -> String) -> String {
        let result = resolve(first: first, expected: expected, fallbackLanguage: fallbackLanguage, redecode: redecode)
        if result.outcome != .kept {
            AppLog.assistant.info("speech script guard engine=\(engine, privacy: .public) outcome=\(result.outcome.rawValue, privacy: .public) lang=\(fallbackLanguage, privacy: .public) inChars=\(first.count) outChars=\(result.text.count)")
        }
        return result.text
    }
}
