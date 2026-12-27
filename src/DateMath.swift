import Foundation

/// Where "now" and "here" come from for math that needs them. Passed in rather
/// than read from the system, so a test gives the same answer on any day.
///
/// A class because it is handed down through every step of an evaluation, and
/// a struct holding a Calendar and a Locale would be copied each time.
final class MathContext {
    let now: Date
    let calendar: Calendar
    let locale: Locale

    /// Only the time zone of `calendar` matters to the answers: dates in notes
    /// are Gregorian whatever calendar the Mac displays.
    init(now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current) {
        self.now = now
        self.calendar = calendar
        self.locale = locale
    }

    /// Today as a day number, in the user's own time zone.
    lazy var today: Int = DateMath.dayNumber(of: now, in: calendar.timeZone)

    /// Whether 03/04/2026 is 4 March here.
    lazy var monthComesFirst: Bool = {
        let order = DateFormatter.dateFormat(fromTemplate: "dM", options: 0, locale: locale) ?? "d/M"
        guard let month = order.firstIndex(of: "M"), let day = order.firstIndex(of: "d") else { return false }
        return month < day
    }()

    lazy var usesTwelveHourClock: Bool =
        (DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: locale) ?? "").contains("a")
}

/// How soon a note's results can go stale. Ordered, so the fastest line in a
/// note decides for the whole note.
enum ClockUse: Int, Comparable {
    /// Nothing in the note depends on the clock.
    case none
    /// `days until 25 Dec`: at midnight.
    case day
    /// `3pm IST in New York`, which only moves when a zone changes its
    /// clocks. Midnight there is not midnight here, so check on the hour.
    case hour
    /// `time in Tokyo`.
    case minute

    static func < (a: ClockUse, b: ClockUse) -> Bool { a.rawValue < b.rawValue }

    /// When to evaluate the note again, or nil for never.
    func nextChange(after now: Date, calendar: Calendar = .current) -> Date? {
        let boundary: DateComponents
        switch self {
        case .none: return nil
        case .day:
            // Not "next 00:00": some zones skip midnight on the night their
            // clocks change.
            return calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)).map(calendar.startOfDay)
        case .hour: boundary = DateComponents(minute: 0, second: 0)
        case .minute: boundary = DateComponents(second: 0)
        }
        return calendar.nextDate(after: now, matching: boundary, matchingPolicy: .nextTime)
    }
}

/// The internal unit tags that mark a `Value` as something other than an
/// amount of something, the way "%" already does. They start with a colon,
/// which the tokenizer never lets into a name, so no note can type one.
enum MathMarker {
    /// Seconds, shown as h:mm.
    static let duration = ":h:mm"
    /// Seconds, shown as h:mm:ss.
    static let durationWithSeconds = ":h:mm:ss"
    /// A day number, see `DateMath.dayNumber`.
    static let date = ":date"
    /// Month * 100 + day. Kept without a year so that `days until party` still
    /// finds the next one after `party = 5 Jan`.
    static let yearlessDate = ":date?"
    /// Minutes since midnight where the question was asked, so a value under
    /// 0 or over 1439 is another day.
    static let twelveHourTime = ":time12"
    static let twentyFourHourTime = ":time24"

    static func isMarker(_ unit: String?) -> Bool { unit?.utf8.first == UInt8(ascii: ":") }
    static func isDuration(_ unit: String?) -> Bool { unit == duration || unit == durationWithSeconds }
    static func isDate(_ unit: String?) -> Bool { unit == date || unit == yearlessDate }
}

/// A date as it was typed. What it means can depend on the region and on
/// today, so it is only worked out during evaluation: parses are cached.
enum DateLiteral: Equatable {
    /// 2026-12-24, or 24 Dec 2026.
    case full(year: Int, month: Int, day: Int)
    /// 24/12/2026: day and month in whichever order the region writes them.
    case numeric(Int, Int, year: Int)
    /// 24 Dec
    case yearless(month: Int, day: Int)
}

/// Calendar arithmetic on whole days, and the shapes dates and durations take
/// in a note.
enum DateMath {

    // MARK: - Days

    /// Days are counted in UTC, where every one is 24 hours, so a clock change
    /// in the user's own zone can never lose or repeat one. The user's zone
    /// only decides which day today is.
    private static let days: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()

    /// The years results may fall in: 1 to 9999.
    private static let dayRange = -719_162...2_932_896

    static func date(ofDay day: Int) -> Date { Date(timeIntervalSince1970: Double(day) * 86400) }

    static func dayNumber(year: Int, month: Int, day: Int) -> Int? {
        let wanted = DateComponents(year: year, month: month, day: day)
        guard let date = days.date(from: wanted) else { return nil }
        // Calendar rolls 31 Feb over to 3 March. There is no such day.
        guard days.dateComponents([.year, .month, .day], from: date) == wanted else { return nil }
        return Int((date.timeIntervalSince1970 / 86400).rounded(.down))
    }

    static func dayNumber(of moment: Date, in zone: TimeZone) -> Int {
        Int(((moment.timeIntervalSince1970 + Double(zone.secondsFromGMT(for: moment))) / 86400).rounded(.down))
    }

    static func value(of literal: DateLiteral, context: MathContext) -> MathExpression.Value? {
        let day: Int?
        switch literal {
        case .full(let year, let month, let dayOfMonth):
            day = dayNumber(year: year, month: month, day: dayOfMonth)
        case .numeric(let first, let second, let year):
            // The region decides, unless a number over 12 already has.
            let monthFirst = second > 12 || (first <= 12 && context.monthComesFirst)
            day = dayNumber(year: year, month: monthFirst ? first : second, day: monthFirst ? second : first)
        case .yearless(let month, let dayOfMonth):
            // 2024, so that 29 Feb is a day.
            guard dayNumber(year: 2024, month: month, day: dayOfMonth) != nil else { return nil }
            return MathExpression.Value(amount: Double(month * 100 + dayOfMonth), unit: MathMarker.yearlessDate)
        }
        return day.map { MathExpression.Value(amount: Double($0), unit: MathMarker.date) }
    }

    private static func year(ofDay day: Int) -> Int { days.component(.year, from: date(ofDay: day)) }

    /// The day a date value stands for. Without a year it is this year's.
    static func day(of value: MathExpression.Value, context: MathContext) -> Int? {
        if value.unit == MathMarker.date { return Int(value.amount) }
        guard value.unit == MathMarker.yearlessDate else { return nil }
        let monthAndDay = Int(value.amount)
        return dayNumber(year: year(ofDay: context.today), month: monthAndDay / 100, day: monthAndDay % 100)
    }

    /// `days until` and `days since`. A date without a year is the next one,
    /// or the last one, with today counting as both.
    static func daysBetweenToday(and value: MathExpression.Value, until: Bool, context: MathContext) -> Int? {
        let today = context.today
        if value.unit == MathMarker.yearlessDate {
            let monthAndDay = Int(value.amount), thisYear = year(ofDay: today)
            // Leap days can be eight years apart, around 1900 and 2100.
            for offset in 0...8 {
                guard let day = dayNumber(year: until ? thisYear + offset : thisYear - offset,
                                          month: monthAndDay / 100, day: monthAndDay % 100) else { continue }
                if until ? day >= today : day <= today { return abs(day - today) }
            }
            return nil
        }
        return day(of: value, context: context).map { until ? $0 - today : today - $0 }
    }

    static func dayCount(_ count: Int) -> MathExpression.Value {
        MathExpression.Value(amount: Double(count), unit: abs(count) == 1 ? "day" : "days")
    }

    /// Moves a day by "3 weeks" or "1 month". Nil for anything that is not a
    /// whole number of days, weeks, months or years: a date has no hours to
    /// add to, and `today + 5` does not say five of what.
    static func moving(_ day: Int, by span: MathExpression.Value, sign: Int) -> Int? {
        guard let unit = span.unit?.lowercased() else { return nil }
        let component: Calendar.Component
        var count = span.amount
        switch unit {
        case "month", "months": component = .month
        case "year", "years": component = .year
        default:
            component = .day
            switch Units.canonical(unit) {
            case "day": break
            case "week": count *= 7
            default: return nil
            }
        }
        // Checked before Int(), which traps on a number it cannot hold. The
        // tolerance is for "2 weeks + 1 day", which reaches here as 2.142857.
        guard abs(count) < 10_000_000, abs(count - count.rounded()) < 1e-6 else { return nil }
        guard let moved = days.date(byAdding: component, value: sign * Int(count.rounded()), to: date(ofDay: day)) else { return nil }
        let result = Int((moved.timeIntervalSince1970 / 86400).rounded(.down))
        return dayRange.contains(result) ? result : nil
    }

    /// `24 Dec - 2 Jan` and `9:00 - 17:30` are how people write from-to, so
    /// a line that is only two dates or times is a subtraction only when it
    /// cannot be read that way: the first has to be the later one. Without
    /// years, a range may also run past New Year.
    static func readsAsRange(_ from: MathExpression.Value, _ to: MathExpression.Value, context: MathContext) -> Bool {
        guard MathMarker.isDate(from.unit), let a = day(of: from, context: context), let b = day(of: to, context: context)
        else { return from.amount <= to.amount }
        if a <= b { return true }
        return from.unit == MathMarker.yearlessDate && to.unit == MathMarker.yearlessDate && a - b > 183
    }

    // MARK: - Display

    static func formatDuration(_ seconds: Double, showsSeconds: Bool) -> String {
        let total = Int(abs(seconds).rounded())
        var text = String(format: "%d:%02d", total / 3600, total / 60 % 60)
        if showsSeconds || total % 60 != 0 { text += String(format: ":%02d", total % 60) }
        return seconds < 0 && total != 0 ? "-" + text : text
    }

    /// Making a DateFormatter is slow enough to notice on every keystroke.
    private static let formatters = NSCache<NSString, DateFormatter>()

    static func formatDate(_ value: MathExpression.Value, locale: Locale) -> String {
        let hasYear = value.unit == MathMarker.date
        let key = "\(locale.identifier) \(hasYear)" as NSString
        let formatter: DateFormatter
        if let cached = formatters.object(forKey: key) {
            formatter = cached
        } else {
            formatter = DateFormatter()
            formatter.calendar = days
            formatter.timeZone = days.timeZone
            formatter.locale = locale
            formatter.setLocalizedDateFormatFromTemplate(hasYear ? "dMMMy" : "dMMM")
            formatters.setObject(formatter, forKey: key)
        }
        let amount = Int(value.amount)
        let day = hasYear ? amount : dayNumber(year: 2024, month: amount / 100, day: amount % 100) ?? 0
        return formatter.string(from: date(ofDay: day))
    }

    // MARK: - Reading

    /// English only, like every other word the math reads.
    static let months: [String: Int] = [
        "january": 1, "jan": 1, "february": 2, "feb": 2, "march": 3, "mar": 3, "april": 4, "apr": 4, "may": 5,
        "june": 6, "jun": 6, "july": 7, "jul": 7, "august": 8, "aug": 8, "september": 9, "sep": 9, "sept": 9,
        "october": 10, "oct": 10, "november": 11, "nov": 11, "december": 12, "dec": 12,
    ]
    static let ordinals: Set<String> = ["st", "nd", "rd", "th"]
    /// Days from today.
    static let dayWords: [String: Int] = ["yesterday": -1, "today": 0, "tomorrow": 1]

    /// Reads a duration or an all-digits date starting at `start`, if there is
    /// one there and nothing glued to either side makes it something else (an
    /// IP address, a map scale, a longer run of colons).
    static func scan(_ scalars: [Unicode.Scalar], at start: Int, insideCall: Bool) -> (token: MathExpression.Token, end: Int)? {
        func digit(_ i: Int) -> Int? {
            guard i < scalars.count, scalars[i].value >= 48, scalars[i].value <= 57 else { return nil }
            return Int(scalars[i].value) - 48
        }
        func isPunctuation(_ i: Int, _ set: String) -> Bool {
            i >= 0 && i < scalars.count && set.unicodeScalars.contains(scalars[i])
        }
        func number(_ i: Int) -> (value: Int, end: Int) {
            var value = 0, end = i
            while let d = digit(end), end - i < 6 { value = value * 10 + d; end += 1 }
            return (value, end)
        }

        let first = number(start)
        guard first.end > start, first.end < scalars.count else { return nil }
        let separator = scalars[first.end]

        if separator == ":" {
            guard first.end - start <= 5, !isPunctuation(start - 1, insideCall ? ".:/" : ".:/,") else { return nil }
            let minutes = number(first.end + 1)
            guard minutes.end - first.end == 3, minutes.value < 60 else { return nil }
            var end = minutes.end
            var seconds = first.value * 3600 + minutes.value * 60
            var showsSeconds = false
            if isPunctuation(end, ":") {
                let part = number(end + 1)
                guard part.end - end == 3, part.value < 60 else { return nil }
                seconds += part.value
                showsSeconds = true
                end = part.end
            }
            guard digit(end) == nil, !(isPunctuation(end, ".:") && digit(end + 1) != nil) else { return nil }
            // 1:25,000 is a map scale.
            if isPunctuation(end, ","), number(end + 1).end - end == 4 { return nil }
            return (.duration(seconds: Double(seconds), showsSeconds: showsSeconds), end)
        }

        guard separator == "-" || separator == "/", !isPunctuation(start - 1, "-/.:,") else { return nil }
        let second = number(first.end + 1)
        guard second.end > first.end + 1, second.end < scalars.count, scalars[second.end] == separator else { return nil }
        let third = number(second.end + 1)
        guard third.end > second.end + 1, digit(third.end) == nil,
              !(isPunctuation(third.end, "-/.:") && digit(third.end + 1) != nil) else { return nil }
        let widths = (first.end - start, second.end - first.end - 1, third.end - second.end - 1)

        // Only years people write about. 2500-10-20 stays a subtraction.
        let years = 1900...2199
        if separator == "-", widths == (4, 2, 2), years.contains(first.value),
           1...12 ~= second.value, 1...31 ~= third.value {
            return (.date(.full(year: first.value, month: second.value, day: third.value)), third.end)
        }
        if widths.0 <= 2, widths.1 <= 2, widths.2 == 4, years.contains(third.value),
           1...31 ~= first.value, 1...31 ~= second.value, min(first.value, second.value) <= 12 {
            return (.date(.numeric(first.value, second.value, year: third.value)), third.end)
        }
        return nil
    }
}
