import Foundation

/// Turns facts, state and the clock into the words every app shows (design sections 5 and 6).
/// Dates and lists are formatted with the locale and calendar the caller passes in.
public struct ReachPresenter: Sendable {
    public let locale: Locale
    public let calendar: Calendar

    /// The reader's own device ("iPhone", "iPad", "Mac"), for "nearby this iPhone"; nil words the
    /// Bluetooth line without it.
    public let here: String?

    public init(locale: Locale, calendar: Calendar, here: String? = nil) {
        self.locale = locale
        self.calendar = calendar
        self.here = here
    }

    // MARK: - Tile

    /// The one short tile status line (section 4's "Tile status" column).
    public func tileStatus(_ facts: ReachFacts, now: Date, settings: ReachSettings) -> ReachText {
        let assessment = ReachAssessment(facts, now: now, settings: settings)
        switch assessment.state {
        case .checking: return ReachText(.checking)
        case .readyLAN, .readyCloud, .nearby: return powerLine(assessment.power, now: now)
        case .notResponding: return ReachText(.tileNoResponse)
        case .goneQuiet:
            guard let last = facts.cloudLastReport else { return ReachText(.tileNoResponse) }
            return ReachText(.tileQuiet, [.text(day(last))])
        }
    }

    // MARK: - Page

    /// The page's status line: Connected, Not responding, Last report, or Checking.
    public func pageStatus(_ facts: ReachFacts, now: Date, settings: ReachSettings) -> ReachText {
        switch state(facts, now: now, settings: settings) {
        case .checking: return ReachText(.checking)
        case .readyLAN: return ReachText(.connected, [.text(pathName(.lan).string(locale: locale))])
        case .readyCloud: return ReachText(.connected, [.text(pathName(.cloud).string(locale: locale))])
        case .nearby:
            return ReachText(.factBluetooth, [.text(heardText(facts, now: now))])
        case .notResponding: return ReachText(.notResponding)
        case .goneQuiet:
            guard let last = facts.cloudLastReport else { return ReachText(.notResponding) }
            return ReachText(.lastReport, [.text(day(last))])
        }
    }

    /// The fact lines of section 2, only the facts this app has, in a fixed order: the
    /// Bluetooth-device note, then Home Wi-Fi, Cloud, Bluetooth.
    public func factLines(_ facts: ReachFacts, now: Date) -> [ReachText] {
        var lines: [ReachText] = []
        if facts.bluetoothOnly { lines.append(ReachText(.bluetoothDevice)) }
        if facts.hasLANPath, let answered = facts.lanAnsweredAt {
            lines.append(ReachText(.factWifi, [.text(ReachText(.wifiAnswered, [.text(dayTime(answered, now: now))]).string(locale: locale))]))
        }
        if let online = facts.cloudOnline, !facts.bluetoothOnly {
            let detail: ReachText
            if online { detail = ReachText(.cloudOnline) } else if let last = facts.cloudLastReport {
                detail = ReachText(.cloudOfflineReport, [.text(dayTime(last, now: now))])
            } else { detail = ReachText(.cloudOffline) }
            lines.append(ReachText(.factCloud, [.text(detail.string(locale: locale))]))
        }
        if facts.bluetoothHeardAt != nil {
            lines.append(ReachText(.factBluetooth, [.text(heardText(facts, now: now))]))
        } else if facts.hasBluetooth, let here {
            lines.append(ReachText(.factBluetooth, [.text(ReachText(.bluetoothNotHeardHere, [.text(here)]).string(locale: locale))]))
        }
        return lines
    }

    /// The control's value line: On/Off while live, "Was on · 3 days ago", or Unknown.
    public func powerLine(_ power: PowerKnowledge, now: Date) -> ReachText {
        switch power {
        case .live(let on, _): return ReachText(on ? .powerOn : .powerOff)
        case .unknown: return ReachText(.unknown)
        case .was(let on, let at, let source):
            let when: String
            switch source {
            case .ourRead: when = age(at, now: now)
            case .lastReport: when = ReachText(.whenAtLastReport, [.text(day(at))]).string(locale: locale)
            }
            return ReachText(.wasValue, [.text(ReachText(on ? .valueOn : .valueOff).string(locale: locale)), .text(when)])
        }
    }

    /// The line under the control after a tap; nil when the tap is done (the value speaks).
    public func tapResult(_ outcome: TapOutcome) -> ReachText? {
        switch outcome {
        case .done: return nil
        case .sentNotConfirmed: return ReachText(.tapResultSentNotConfirmed)
        case .didNotRespond(let tried):
            let names = tried.map { pathName($0).string(locale: locale) }
            return ReachText(.tapResultFailed, [.text(list(names))])
        }
    }

    /// "N unknown" for a room or page header; nil when nothing is unknown.
    public func unknownCount(_ count: Int) -> ReachText? {
        count > 0 ? ReachText(.countUnknown, [.number(count)]) : nil
    }

    // MARK: - Pieces

    func pathName(_ path: ReachPath) -> ReachText {
        switch path {
        case .lan: return ReachText(.pathLAN)
        case .cloud: return ReachText(.pathCloud)
        case .bluetooth: return ReachText(.pathBluetooth)
        }
    }

    private func heardText(_ facts: ReachFacts, now: Date) -> String {
        guard let heard = facts.bluetoothHeardAt else { return ReachText(.unknown).string(locale: locale) }
        if let here { return ReachText(.bluetoothHeardHere, [.text(here), .text(age(heard, now: now))]).string(locale: locale) }
        return ReachText(.bluetoothHeard, [.text(age(heard, now: now))]).string(locale: locale)
    }

    /// "13 Dec" (day and month, in the caller's locale).
    func day(_ date: Date) -> String {
        formatter("dMMM").string(from: date)
    }

    /// "20:03" on the same day as `now`, else "20:03, 13 Dec" (order per locale).
    func dayTime(_ date: Date, now: Date) -> String {
        calendar.isDate(date, inSameDayAs: now) ? formatter("jm").string(from: date) : formatter("dMMMjm").string(from: date)
    }

    /// "3 days ago", "12 minutes ago".
    func age(_ date: Date, now: Date) -> String {
        let relative = RelativeDateTimeFormatter()
        relative.locale = locale
        relative.calendar = calendar
        relative.unitsStyle = .full
        return relative.localizedString(for: date, relativeTo: now)
    }

    private func list(_ items: [String]) -> String {
        let formatter = ListFormatter()
        formatter.locale = locale
        return formatter.string(from: items) ?? items.joined(separator: ", ")
    }

    private func formatter(_ template: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter
    }
}
