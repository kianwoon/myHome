import DayNight
import SwiftUI
import UIKit

/// The current Day / Night phase by local time, published to the app root. Recomputed at the next
/// change, when the clock or time zone changes, and when the app comes to the front. With no
/// configured hours (`GlowTheme.dayHours`) and no launch override, `scheme` is nil and the app
/// follows the system appearance.
@MainActor
final class DayPhaseClock: ObservableObject {
    /// Launch argument `-MyHomeDayPhase day|night` (read through UserDefaults) forces a phase for testing.
    static let overrideKey = "MyHomeDayPhase"

    @Published private(set) var phase: DayPhase?

    private let hours: DayHours?
    private let forced: DayPhase?
    private var timer: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []

    init(hours: DayHours? = GlowTheme.dayHours) {
        self.hours = hours
        switch UserDefaults.standard.string(forKey: Self.overrideKey)?.lowercased() {
        case "day": forced = .day
        case "night": forced = .night
        default: forced = nil
        }
        refresh()
        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            UIApplication.significantTimeChangeNotification,
            .NSSystemTimeZoneDidChange,
            UIApplication.didBecomeActiveNotification,
        ]
        observers = names.map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            }
        }
    }

    deinit {
        timer?.cancel()
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    /// The colour scheme to force on the root; nil leaves the system appearance in charge.
    var scheme: ColorScheme? {
        switch phase {
        case .day: return .light
        case .night: return .dark
        case nil: return nil
        }
    }

    /// Recomputes the phase and re-arms the timer for the next change.
    func refresh() {
        timer?.cancel()
        if let forced {
            phase = forced
            return
        }
        guard let hours else {
            phase = nil
            return
        }
        var calendar = Calendar.current
        calendar.timeZone = TimeZone.current
        let now = Date()
        phase = hours.phase(at: now, calendar: calendar)
        let wake = hours.nextChange(after: now, calendar: calendar)
        timer = Task { [weak self] in
            let delay = max(wake.timeIntervalSinceNow, 0)
            try? await Task.sleep(nanoseconds: UInt64((delay * 1_000_000_000).rounded(.up)))
            guard !Task.isCancelled else { return }
            self?.refresh()
        }
    }
}
