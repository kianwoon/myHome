import Foundation

/// Every wording key of the Scheduler's one table (Resources/Localizable.xcstrings).
public enum SchedulerText: String, CaseIterable, Sendable {
    case title = "page.title"
    case empty = "page.empty"
    case active = "section.active"
    case paused = "section.paused"
    case unread = "section.unread"
    case allRooms = "filter.all"
    case room = "filter.label"
    case retry = "action.retry"
    case readAgain = "action.readAgain"
    case open = "action.open"
    case edit = "action.edit"
    case delete = "action.delete"
    case confirmDelete = "action.confirmDelete"
    case cancel = "action.cancel"
    case more = "action.more"
    case viewOnly = "row.viewOnly"
    case enabled = "row.enabled"
    case viewOnlyNote = "note.viewOnly"
    case away = "note.away"
    case noOffTime = "note.noOffTime"
    case onlyLights = "note.onlyLights"
    case lightsUnread = "note.lightsUnread"
    case everyDay = "days.every"
    case once = "days.once"
    case dayRun = "days.run"
    case daySeparator = "days.separator"
    case separator = "list.separator"
    case deleteTitle = "delete.title"
    case deleteMessage = "delete.message"
    case deleteMessageLight = "delete.message.light"
    case deleteMessageLights = "delete.message.lights"
    case failure = "failure.one"
    case failureLights = "failure.lights"
    case lightNeedsDay = "edit.lightNeedsDay"
    case noticeTitle = "notice.title"
    case noticeOutdated = "notice.outdated"
    case noticeLost = "notice.lost"
    case noticeLostTitle = "notice.lost.title"
    case noticeCopy = "notice.copy"
    case noticeClose = "notice.close"
    case stillWaiting = "change.slow"
    case panelWaits = "change.panel"
    case panelDropped = "panel.dropped"
    case panelUnread = "panel.unread"
    case notKnown = "unread.unknown"
    case shownFrom = "unread.shown"
    case nextOne = "next.one"
    case nextMany = "next.many"
    case nextTomorrow = "next.tomorrow"
    case nextWeekday = "next.weekday"
    case readProgress = "read.progress"
    case readNow = "read.now"
    case readAgo = "read.ago"

    public var string: String { ScheduleCatalog.text(rawValue) }

    /// Texts and counts, in the table's order.
    public func callAsFunction(_ arguments: CVarArg...) -> String {
        String(format: string, locale: .current, arguments: arguments)
    }
}

/// The package's string table: compiled in Xcode builds; command-line SwiftPM copies the raw
/// catalog, whose source language is then read from the file (as `ReachCatalog` does).
enum ScheduleCatalog {
    static func text(_ key: String) -> String {
        let looked = Bundle.module.localizedString(forKey: key, value: nil, table: nil)
        return looked != key ? looked : raw[key] ?? key
    }

    private struct File: Decodable {
        struct Entry: Decodable { let localizations: [String: Localization] }
        struct Localization: Decodable { let stringUnit: Unit }
        struct Unit: Decodable { let value: String }
        let sourceLanguage: String
        let strings: [String: Entry]
    }

    static let raw: [String: String] = {
        guard let url = Bundle.module.url(forResource: "Localizable", withExtension: "xcstrings"),
              let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(File.self, from: data) else { return [:] }
        return file.strings.compactMapValues { $0.localizations[file.sourceLanguage]?.stringUnit.value }
    }()
}
