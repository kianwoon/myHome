// The conversation id some chat providers require on every request: one
// stable value per conversation, sent in a header whose NAME is the user's
// configuration (Mac: UserDefaults; iPhone/iPad: the agent plist), never code.
// No name configured = no header. The value is a random UUID made when the
// conversation starts, so it carries nothing about the household; it is never
// logged.
import Foundation

public enum ConversationHeader {
    /// Longest value a provider has to accept; a UUID is far shorter.
    public static let maxValueLength = 256

    /// A fresh id for a new conversation.
    public static func newID() -> String { UUID().uuidString }

    /// The configured header name, trimmed; nil when empty or not a valid HTTP token.
    public static func name(_ raw: String?) -> String? {
        guard let name = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        return name.unicodeScalars.allSatisfy(isTokenCharacter) ? name : nil
    }

    /// Sets the header when a name is configured; a missing or unusable id becomes a fresh one.
    public static func apply(name raw: String?, id: String?, to request: inout URLRequest) {
        guard let name = name(raw) else { return }
        if let id, isValidValue(id) {
            request.setValue(id, forHTTPHeaderField: name)
        } else {
            request.setValue(newID(), forHTTPHeaderField: name)
        }
    }

    /// Visible ASCII (spaces allowed inside), within the length limit.
    static func isValidValue(_ value: String) -> Bool {
        !value.isEmpty && value.count <= maxValueLength && value.utf8.allSatisfy { (0x20...0x7E).contains($0) }
            && value.trimmingCharacters(in: .whitespaces) == value
    }

    /// RFC 9110 token characters.
    private static func isTokenCharacter(_ scalar: Unicode.Scalar) -> Bool {
        guard scalar.isASCII else { return false }
        if CharacterSet.alphanumerics.contains(scalar) { return true }
        return "!#$%&'*+-.^_`|~".unicodeScalars.contains(scalar)
    }
}
