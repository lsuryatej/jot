import Foundation

/// What makes a note the one for a day. The note is found by its `daily` key,
/// never by its heading, so the heading is the user's to change.
///
/// Foundation only, so the command-line tool can compile it and make the same
/// note.
enum DailyNote {
    /// `yyyy-MM-dd`, in the Gregorian calendar and plain digits whatever the
    /// user's own calendar is, so that changing it does not lose the note. The
    /// time zone is `calendar`'s: the day is the one on the user's clock.
    static func key(for date: Date, calendar: Calendar) -> String {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        let day = gregorian.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", day.year ?? 0, day.month ?? 0, day.day ?? 0)
    }

    /// What a new one says: the date as a heading, written the way the user
    /// writes dates, and an empty line to type on.
    static func text(for date: Date, calendar: Calendar, locale: Locale) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateStyle = .full
        formatter.timeStyle = .none
        return "# \(formatter.string(from: date))\n"
    }
}
