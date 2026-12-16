import Foundation
@testable import HomeReach

/// Fixture settings (tests may hold literals; production reads them from configuration).
func fixtureSettings() -> ReachSettings {
    try! ReachSettings(nearbyHoldSeconds: 300, bluetoothValueFreshSeconds: 600, quietAfterDays: 30,
                       tapBudgetSeconds: 10, lanFreshSeconds: 120)
}

let fixtureLocale = Locale(identifier: "en_GB")
let fixtureCalendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Kuala_Lumpur")!
    calendar.locale = fixtureLocale
    return calendar
}()

/// A local time on a date in the fixture calendar.
func at(_ day: Int, _ month: Int, _ hour: Int, _ minute: Int, year: Int = 2026) -> Date {
    fixtureCalendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
}
