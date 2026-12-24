import Foundation

// Durations, dates, time zones and results that go stale. Everything runs
// against a fixed clock, so the answers never depend on when or where the
// suite runs: Thursday 24 December 2026, 09:38 in India, British date order.

private func moment(_ text: String, zone: String = "Asia/Kolkata") -> Date {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(identifier: zone)
    formatter.dateFormat = "yyyy-MM-dd HH:mm"
    return formatter.date(from: text)!
}

func mathContext(
    _ now: String = "2026-12-24 09:38", zone: String = "Asia/Kolkata", locale: String = "en_GB"
) -> MathContext {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: zone)!
    return MathContext(now: moment(now, zone: zone), calendar: calendar, locale: Locale(identifier: locale))
}

private func margin(_ text: String, _ context: MathContext = mathContext()) -> [String?] {
    MathExpression.evaluateLines(text.components(separatedBy: "\n"), context: context).map { $0?.text }
}

private func last(_ text: String, _ context: MathContext = mathContext()) -> String? {
    margin(text, context).last ?? nil
}

func runMathTimeTests() {

    // MARK: - Durations

    suite("durations: arithmetic") {
        equal(last("1:30 + 0:45"), "2:15", "h:mm adds")
        equal(last("17:30 - 9:15"), "8:15", "and subtracts")
        equal(last("0:45 minus 1:30"), "-0:45", "the word minus always subtracts, below zero too")
        equal(last("1:30 * 3"), "4:30", "times a number")
        equal(last("3 * 1:30"), "4:30", "either way round")
        equal(last("1:30 / 2"), "0:45", "divided by a number")
        equal(last("20:00 + 7:30"), "27:30", "past 24 hours keeps counting hours")
        equal(last("99:59 + 0:01"), "100:00", "three-digit hours")
        equal(last("1:30:15 + 0:00:50"), "1:31:05", "h:mm:ss")
        equal(last("1:30 + 0:00:30"), "1:30:30", "seconds show once either side has them")
        equal(last("0:30:30 + 0:29:30"), "1:00:00", "and stay shown when they come to nothing")
        equal(last("0:45 / 2"), "0:22:30", "seconds show when the answer needs them")
        equal(last("(1:30 + 0:45) * 2"), "4:30", "inside parentheses")
        equal(last("1:30 + 20%"), "1:48", "a percentage of a duration")
        equal(last("x = 1:30\nx * 2"), "3:00", "in a variable")
        equal(last("max(1:30, 0:45)"), "1:30", "as function arguments")
    }

    suite("durations meet time units: the left side decides, as everywhere else") {
        equal(last("1:30 + 20 min"), "1:50", "h:mm plus minutes")
        equal(last("1:30 + 20 minutes"), "1:50", "spelled out")
        equal(last("1:30 + 20 mins"), "1:50", "and the everyday short form")
        equal(last("1:30 + 2 h"), "3:30", "plus hours")
        equal(last("1:30 + 45 sec"), "1:30:45", "plus seconds")
        equal(last("20 min + 1:30"), "110 min", "minutes plus h:mm stays minutes")
        equal(last("1:30 to min"), "90 min", "converted")
        equal(last("1:30 in hours"), "1.5 h", "to hours")
    }

    suite("durations refuse what has no reading") {
        for line in ["1:30 + 5", "5 + 1:30", "1:30 + 3 km", "1:30 + 3 sets", "1:30 * 3 sets", "1:30 * 0:45", "1:30 / 0:45",
                     "1:30 ^ 2", "1:30 / 0", "sqrt(1:30)", "max(1:30, 5)", "1:30 + $5", "1:30 to km", "1:30%",
                     "1:30 * 99999999999999999999"] {
            equal(last(line), nil, line)
        }
    }

    suite("durations under a total") {
        equal(margin("1:30\n0:45\ntotal"), [nil, nil, "2:15"], "bare durations count without showing a result")
        equal(last("1:30\n0:45\naverage"), "1:07:30", "average")
        equal(last("1:30\n0:45\ncount"), "2", "count")
        equal(last("a = 1:30\n0:45 + 0:15\ntotal"), "2:30", "beside lines that show one")
        equal(last("1:30\n20 min\ntotal"), "1:50", "beside time units")
        equal(last("12:30\n12\n15\ntotal"), "27", "a stray time among numbers is still ignored, as in 1.7")
        equal(last("start = 9:00\n50\ntotal"), "50", "and so is a named one")
        equal(last("12:30\n12\ncount"), "1", "count agrees")
        equal(last("1:30 + 0:45\n5\ntotal"), nil, "a worked-out duration plus a number has no total")
    }

    // MARK: - Dates

    suite("dates: days until and since") {
        equal(last("days until 25 Dec"), "1 day", "tomorrow")
        equal(last("days until 24 Dec"), "0 days", "today")
        equal(last("days until 23 Dec"), "364 days", "a date without a year is the next one")
        equal(last("days until 1 Jan 2027"), "8 days", "with a year")
        equal(last("Days until December 31, 2026"), "7 days", "month first, any case")
        equal(last("days until 31st Dec"), "7 days", "an ordinal")
        equal(last("days until 2027-01-01"), "8 days", "ISO")
        equal(last("days until 20 Dec 2026"), "-4 days", "already gone is negative")
        equal(last("days since 1 Jan 2026"), "357 days", "since")
        equal(last("days since 25 Dec"), "364 days", "since, without a year, is the last one")
        equal(last("days until tomorrow"), "1 day", "a day word")
        equal(last("party = 5 Jan\ndays until party"), "12 days", "a variable keeps meaning the next one")
        equal(last("n = days until 25 Dec\nn * 2"), "2 day", "the answer is a number of days")
        equal(last("days until 29 Feb"), "432 days", "29 Feb waits for a leap year")
        equal(last("days = 3\ndays until 25 Dec"), "1 day", "a variable called days is a different thing")
        equal(last("days until 4 Jan 2027 to weeks"), "1.5714 week", "and converts")
    }

    suite("dates: arithmetic follows the calendar") {
        equal(last("24 Dec 2026 + 3 weeks"), "14 Jan 2027", "weeks")
        equal(last("today + 10 days"), "3 Jan 2027", "from today")
        equal(last("10 days + today"), "3 Jan 2027", "either way round")
        equal(last("tomorrow + 1 week"), "1 Jan 2027", "from tomorrow")
        equal(last("today - 2 days"), "22 Dec 2026", "backwards")
        equal(last("2026-12-24 + 1 day"), "25 Dec 2026", "from an ISO date")
        equal(last("31 Jan 2026 + 1 month"), "28 Feb 2026", "a month from the 31st is the end of February")
        equal(last("31 Jan 2028 + 1 month"), "29 Feb 2028", "in a leap year too")
        equal(last("29 Feb 2028 + 1 year"), "28 Feb 2029", "a year from a leap day")
        equal(last("25 Dec + 1 week"), "1 Jan 2027", "without a year means this year")
        equal(last("x = 24 Dec 2026\nx + 3 weeks"), "14 Jan 2027", "in a variable")
        equal(margin("x = 24 Dec 2026\ny = 5 Jan"), ["24 Dec 2026", "5 Jan"], "which shows the date it holds")
        equal(last("24 Dec 2026 + 3 weeks", mathContext(locale: "en_US")), "Jan 14, 2027", "written the user's way")
    }

    suite("dates: difference in days") {
        equal(last("24 Dec 2026 - 1 Jan 2026"), "357 days", "date minus date")
        equal(last("2026-12-24 - 2026-12-01"), "23 days", "ISO")
        equal(last("25 Dec 2026 - today"), "1 day", "with a day word")
        equal(last("a = 1 Mar 2026\nb = 1 Apr 2026\na - b"), "-31 days", "variables may go negative")
        equal(last("25 Dec - 1 Dec"), "24 days", "no years, clearly not a range")
    }

    suite("dates: clock changes never move a day") {
        // New York springs forward on 8 March 2026 and falls back on 1 November.
        for (now, expected) in [("2026-03-07 23:59", "2 days"), ("2026-03-08 00:01", "1 day"), ("2026-03-08 23:59", "1 day")] {
            equal(last("days until 9 Mar 2026", mathContext(now, zone: "America/New_York")), expected, "spring, at \(now)")
        }
        equal(last("today + 1 day", mathContext("2026-10-31 23:30", zone: "America/New_York")), "1 Nov 2026", "into the long day")
        equal(last("today + 1 day", mathContext("2026-11-01 23:30", zone: "America/New_York")), "2 Nov 2026", "and out of it")
        equal(last("today + 1 day", mathContext("2026-09-05 23:30", zone: "America/Santiago")), "6 Sep 2026",
              "into a day that has no midnight")
    }

    suite("dates: 03/04/2026 follows the region, unless only one order is possible") {
        equal(last("03/04/2026 + 1 day"), "4 Apr 2026", "day first in Britain")
        equal(last("03/04/2026 + 1 day", mathContext(locale: "en_IN")), "4 Apr 2026", "and India")
        equal(last("03/04/2026 + 1 day", mathContext(locale: "en_US")), "Mar 5, 2026", "month first in the US")
        equal(last("17/09/2026 + 1 day", mathContext(locale: "en_US")), "Sep 18, 2026", "17 can only be a day")
        equal(last("09/17/2026 + 1 day"), "18 Sep 2026", "in either place")
        equal(last("24-12-2026 + 1 day"), "25 Dec 2026", "with dashes")
        // The parse is remembered per line, so the order must not be.
        equal(last("03/04/2026 + 1 day"), "4 Apr 2026", "the same line, back in Britain")
    }

    suite("dates refuse what has no reading") {
        for line in ["today + 5", "today + 2 h", "today + 1.5 days", "today + 3 km", "today * 2", "today + tomorrow", "5 days - 25 Dec",
                     "20% of 25 Dec", "24 Dec 2026 + 20%", "31 Feb 2026 + 1 day", "24 Dec 2026 to km", "days until 5", "days until lunch",
                     "24 Dec 2026 + 99999999999999999999 days", "24 Dec 2026 + 99999999999999999999 years", "abs(today)", "today ^ 2",
                     "24 Dec 2026 + 9000 years"] {
            equal(last(line), nil, line)
        }
        equal(last("10 + 0\ntoday + 1 day\n5 + 0\ntotal"), "15", "a date is not an amount, so a total skips it")
    }

    // MARK: - Time zones

    suite("time zones: a time somewhere, somewhere else") {
        equal(last("3pm IST in New York"), "4:30 AM", "IST is India")
        equal(last("15:30 London to Tokyo"), "00:30 +1 day", "a 24-hour question gets a 24-hour answer, and the day")
        equal(last("9am Tokyo in Los Angeles"), "4:00 PM -1 day", "the day before")
        equal(last("9:15 am nyc to mumbai"), "7:45 PM", "short names and other cities")
        equal(last("noon UTC to IST"), "5:30 PM", "noon")
        equal(last("midnight London in Paris"), "1:00 AM", "midnight")
        equal(last("12am UTC to GMT"), "12:00 AM", "12am is midnight")
        equal(last("15:30 São Paulo to London"), "18:30", "accents")
        equal(last("15:30 Port of Spain to London"), "19:30", "a name with a small word in it")
        equal(last("3pm London in New York", mathContext("2026-03-15 12:00")), "11:00 AM", "the weeks when only one has changed clocks")
        equal(last("3pm EST in London", mathContext("2026-07-01 12:00")), "9:00 PM", "EST is standard time even in July")
        equal(last("3pm ET in London", mathContext("2026-07-01 12:00")), "8:00 PM", "ET follows the season")
        for line in ["3pm IST in Narnia", "3pm in New York", "25:00 London to Tokyo", "13pm London to Tokyo", "3 London to Tokyo",
                     "3:30:10 London to Tokyo", "call at 3pm IST in New York", "3pm IST in New York office", "3pm to 5pm"] {
            equal(last(line), nil, line)
        }
    }

    suite("time zones: the time now") {
        equal(last("time in Tokyo"), "13:08", "now")
        equal(last("Time in New York?"), "23:08 -1 day", "yesterday there")
        equal(last("time in Tokyo", mathContext(locale: "en_US")), "1:08 PM", "the user's own clock style")
        equal(last("time in Tokyo", mathContext("2026-12-24 21:00")), "00:30 +1 day", "tomorrow there")
        equal(last("time in the office"), nil, "not a place")
        equal(last("time = 2 h\ntime in min"), "120 min", "a variable called time still converts")
        equal(last("time = 2 h\ntime in Tokyo"), nil, "and wins over the clock")
    }

    // MARK: - Going stale

    suite("results that depend on now") {
        func use(_ text: String) -> ClockUse { MathExpression.clockUse(of: text.components(separatedBy: "\n")) }
        equal(use("rent = 1200\nmeet at 3:30\ntoday\n25 Dec\n1:30 + 0:45\n24 Dec 2026 + 3 weeks"), .none, "nothing here does")
        equal(use("milk\ndays until 25 Dec"), .day, "a countdown changes daily")
        equal(use("today + 3 days"), .day, "so does today")
        equal(use("25 Dec + 1 week"), .day, "and a date with no year")
        equal(use("3pm IST in New York"), .hour, "a conversion can change with the clocks")
        equal(use("today + 3 days\ntime in Tokyo"), .minute, "the fastest one decides")
        check(MathExpression.dependsOnNow(["time in Tokyo"]), "dependsOnNow")
        check(!MathExpression.dependsOnNow(["2 + 2"]), "and not")

        let context = mathContext()
        func next(_ use: ClockUse) -> Date? { use.nextChange(after: context.now, calendar: context.calendar) }
        equal(next(.none), nil, "nothing to wait for")
        equal(next(.minute), moment("2026-12-24 09:39"), "the next minute")
        equal(next(.hour), moment("2026-12-24 10:00"), "the next hour")
        equal(next(.day), moment("2026-12-25 00:00"), "the next midnight")

        let note = MathExpression.evaluateNote(["2 + 2", "time in Tokyo"], context: context)
        equal(note.results.map { $0?.text }, ["4", "13:08"], "evaluateNote gives the results")
        equal(note.clockUse, .minute, "and when they go stale, from the same pass")
    }

    suite("nothing cached remembers the time") {
        for line in ["days until 25 Dec", "today + 1 day", "time in Tokyo", "25 Dec + 1 week"] {
            let before = last(line)
            check(before != last(line, mathContext("2027-02-01 10:00")), "\(line) moves with the clock")
            equal(last(line), before, "\(line) and back")
        }
    }
}
