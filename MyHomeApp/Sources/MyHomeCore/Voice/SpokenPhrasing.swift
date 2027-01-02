// baseline-guard:allow new source file, no prior baseline
// allow-hardcode: spoken UI copy (output wording), not a matching/scoring list.
// Short spoken form of an assistant reply. The on-screen text (HUD, command
// bar) keeps the full detail; speech gives only the outcome: "Turned on Desk
// Lamp.", "Desk Lamp didn't answer.", "Done, but Fan is offline." Status
// detail such as timings, retry counts and transport notes is never spoken.
import Foundation

public enum SpokenPhrasing {
    /// Names listed in one spoken group; more are counted ("3 devices").
    static let maxSpokenNames = 2

    public static func text(for reply: AssistantReply) -> String {
        if let spoken = reply.spoken { return spoken }
        if let result = reply.result, case .executed = result.disposition, !result.outcomes.isEmpty {
            return executed(result)
        }
        switch reply.kind {
        case .error, .needsConfirmation, .ambiguous, .executed:
            return firstClause(withoutAsides(reply.text))
        case .status, .planned, .info:
            return withoutAsides(reply.text)
        case .dismissed:
            return ""
        }
    }

    /// Short buckets a device outcome is spoken in.
    enum Short: Equatable {
        case done, sent, noAnswer, refused, offline, unreachable, keptOn, unsupported

        init(_ status: OutcomeStatus) {
            switch status {
            case .confirmed: self = .done
            case .unverified: self = .sent
            case .uncertain: self = .noAnswer
            case .rejected: self = .refused
            case .denied(let why): self = why.contains("offline") ? .offline : .unreachable
            case .keptOn: self = .keptOn
            case .unsupported: self = .unsupported
            }
        }

        /// Verb phrase after the device name(s).
        func phrase(plural: Bool) -> String {
            switch self {
            case .done: return "done"
            case .sent: return "didn't confirm yet"
            case .noAnswer: return "didn't answer"
            case .refused: return "refused"
            case .offline: return plural ? "are offline" : "is offline"
            case .unreachable: return "can't be reached"
            case .keptOn: return plural ? "are set to Keep on" : "is set to Keep on"
            case .unsupported: return "can't do that"
            }
        }
    }

    static func executed(_ result: CommandResult) -> String {
        let all = result.outcomes
        let good = all.filter { $0.status.isSuccess }
        if good.count == all.count {
            return CommandPhrasing.done(result.command, target: CommandPhrasing.targetPhrase(good.map(\.device), scope: result.scope)) + "."
        }
        // Group the rest by short reason, in first-seen order.
        var order: [Short] = []
        var groups: [Short: [DeviceSummary]] = [:]
        for outcome in all where !outcome.status.isSuccess {
            let key = Short(outcome.status)
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(outcome.device)
        }
        if good.isEmpty, order == [.sent] {
            return "Sent to \(names(groups[.sent] ?? []))."
        }
        let problems = order.map { key -> String in
            let devices = groups[key] ?? []
            return "\(names(devices)) \(key.phrase(plural: devices.count > 1))"
        }
        let joined = CommandPhrasing.list(problems, conjunction: "and")
        return good.isEmpty ? capitalized(joined) + "." : "Done, but \(joined)."
    }

    static func names(_ devices: [DeviceSummary]) -> String {
        if devices.count <= maxSpokenNames { return CommandPhrasing.list(devices.map(\.name), conjunction: "and") }
        return CommandPhrasing.targetPhrase(devices, scope: nil)
    }

    /// Drops "(...)" asides: they hold detail for the screen.
    static func withoutAsides(_ text: String) -> String {
        var out = ""
        var depth = 0
        for ch in text {
            if ch == "(" { depth += 1; continue }
            if ch == ")", depth > 0 { depth -= 1; continue }
            if depth == 0 { out.append(ch) }
        }
        return out.replacingOccurrences(of: "  ", with: " ")
            .replacingOccurrences(of: " .", with: ".")
            .replacingOccurrences(of: " ?", with: "?")
            .trimmingCharacters(in: .whitespaces)
    }

    /// The first sentence, cut at ";" too: "That took too long; the device
    /// may still apply it." → "That took too long."
    static func firstClause(_ text: String) -> String {
        let chars = Array(text)
        for (i, ch) in chars.enumerated() {
            let atEnd = i + 1 == chars.count || chars[i + 1] == " "
            if ch == ";" { return String(chars[..<i]).trimmingCharacters(in: .whitespaces) + "." }
            if ".?!".contains(ch), atEnd { return String(chars[...i]).trimmingCharacters(in: .whitespaces) }
        }
        return text
    }

    static func capitalized(_ text: String) -> String {
        guard let first = text.first else { return text }
        return first.uppercased() + text.dropFirst()
    }
}

extension AssistantReply {
    /// What the voice says; `text` stays the full on-screen reply.
    public var spokenText: String { SpokenPhrasing.text(for: self) }
}
