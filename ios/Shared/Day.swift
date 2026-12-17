import Foundation

/// A calendar date in the person's time zone, written as the page writes it: "YYYY-MM-DD".
/// Stored as days since 1970-01-01 in the proleptic Gregorian calendar, so arithmetic never meets DST.
struct Day: Hashable, Comparable, CustomStringConvertible {
    let ordinal: Int

    init(ordinal: Int) { self.ordinal = ordinal }

    init(year: Int, month: Int, day: Int) {
        // Days from civil (H. Hinnant), valid for every Gregorian date.
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let mp = (month + 9) % 12
        let doy = (153 * mp + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        ordinal = era * 146097 + doe - 719468
    }

    /// Strict ISO date; nil for anything else, including impossible dates such as 2026-02-30.
    init?(_ text: String) {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        guard text.count == 10, parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              parts.allSatisfy({ $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }),
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
              (1...12).contains(month), day >= 1 else { return nil }
        let candidate = Day(year: year, month: month, day: day), check = candidate.components
        guard check.year == year, check.month == month, check.day == day else { return nil }
        self = candidate
    }

    /// The local date of an instant.
    init(_ date: Date, calendar: Calendar = .current) {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        self.init(year: parts.year ?? 1970, month: parts.month ?? 1, day: parts.day ?? 1)
    }

    static var today: Day { Day(Date()) }

    var components: (year: Int, month: Int, day: Int) {
        let z = ordinal + 719468
        let era = (z >= 0 ? z : z - 146096) / 146097
        let doe = z - era * 146097
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let day = doy - (153 * mp + 2) / 5 + 1
        let month = mp < 10 ? mp + 3 : mp - 9
        return (yoe + era * 400 + (month <= 2 ? 1 : 0), month, day)
    }

    var description: String {
        let (y, m, d) = components
        return String(format: "%04d-%02d-%02d", y, m, d)
    }

    func adding(_ days: Int) -> Day { Day(ordinal: ordinal + days) }

    /// As JavaScript's getDay(): Sunday is 0. 1970-01-01 was a Thursday.
    var weekday: Int { ((ordinal % 7) + 7 + 4) % 7 }

    /// 1 for January 1st, as java.time's getDayOfYear.
    var dayOfYear: Int { ordinal - Day(year: components.year, month: 1, day: 1).ordinal + 1 }

    /// This date at a local wall-clock time. A time skipped by a DST change moves forward, as in java.time.
    func at(hour: Int, minute: Int, calendar: Calendar = .current) -> Date? {
        let (y, m, d) = components
        return calendar.date(from: DateComponents(year: y, month: m, day: d, hour: hour, minute: minute))
    }

    static func < (a: Day, b: Day) -> Bool { a.ordinal < b.ordinal }
}
