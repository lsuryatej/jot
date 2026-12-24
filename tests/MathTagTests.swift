import Foundation

// `prev`, totals by tag, names the user has taken, and above all the lines
// that must stay blank.

private func margin(_ text: String, _ context: MathContext = mathContext()) -> [String?] {
    MathExpression.evaluateLines(text.components(separatedBy: "\n"), context: context).map { $0?.text }
}

private func last(_ text: String) -> String? { margin(text).last ?? nil }

func runMathTagTests() {
    let ratesWereEnabled = CurrencyRates.liveRatesEnabled
    defer { CurrencyRates.liveRatesEnabled = ratesWereEnabled }
    CurrencyRates.liveRatesEnabled = false

    suite("prev is the nearest result above") {
        equal(last("10 + 5\nprev * 2"), "30", "the line above")
        equal(last("10 + 5\n\nwords\n7\nprev"), "15", "past blanks, prose and bare numbers, which show no result")
        equal(margin("2 + 2\nprev + 1\nprev + 1"), ["4", "5", "6"], "chains")
        equal(last("10\n20\ntotal\nprev / 2"), "15", "a total is a result")
        equal(last("1:30 + 0:45\nPrev + 0:15"), "2:30", "keeps a duration, any case")
        equal(last("24 Dec 2026 + 1 week\nprev + 1 day"), "1 Jan 2027", "and a date")
        equal(last("5 km + 3 km\nprev to m"), "8000 m", "and a unit")
        equal(last("prev * 2"), nil, "nothing above")
        equal(last("prev"), nil, "on its own at the top")
        equal(last("5 + 5\n5 USD + 3 EUR\nprev * 2"), "rates off", "never reaches past a sum that could not be worked out")
        equal(last("prev = 3\n10 + 5\nprev * 2"), "6", "a variable called prev wins")
        equal(last("2 + 2\nprev\ntotal"), "8", "and the line counts like any other")
    }

    suite("totals by tag") {
        let note = "coffee 4.50 #food\nbus 2.75 #travel\n\nlunch 12 #Food\n"
        equal(last(note + "total #food"), "16.5", "gathers from the whole note above, any case")
        equal(last(note + "average #food"), "8.25", "average")
        equal(last(note + "count #food"), "2", "count")
        equal(last(note + "Total #travel:"), "2.75", "the usual spellings")
        equal(last(note + "total: #food"), "16.5", "colon before the tag")
        equal(last(note + "total #rent"), nil, "a tag nobody used")
        equal(last("total #food\ncoffee 4 #food"), nil, "only lines above it")
        equal(margin(note + "total #food"), [nil, nil, nil, nil, "16.5"], "the tagged lines show nothing")
        equal(last("a 1 #x #y\nb 2 #y\ntotal #y"), "3", "a line can carry two tags")
        equal(last("total #food"), nil, "alone")
    }

    suite("which number a tagged line gives") {
        func food(_ line: String) -> String? { last(line + "\ntotal #food") }
        equal(food("coffee #food"), nil, "none")
        equal(food("2 coffees 9 #food"), nil, "two numbers are ambiguous")
        equal(food("4.50 #food"), "4.5", "just the number")
        equal(food("#food 4.50 coffee"), "4.5", "tag first")
        equal(food("coffee $4.50 #food"), "4.5 usd", "dollars")
        equal(food("coffee 4.50 EUR #food"), "4.5 EUR", "a currency code")
        equal(food("spent 40 all in #food"), "40", "an ordinary word is not a currency")
        equal(food("flour 2 kg #food"), "2 kg", "a unit")
        equal(food("cooking 0:45 #food"), "0:45", "a duration")
        equal(food("- coffee 4.50 #food"), "4.5", "in a bullet the dash is not a minus")
        equal(food("- 4.50 #food"), "4.5", "even right before the number")
        equal(food("- [x] coffee 4.50 #food"), "4.5", "a checklist line")
        equal(food("1. coffee 4.50 #food"), "4.5", "a numbered line")
        equal(food("coffee - 4.50 #food"), "4.5", "a dash used as punctuation")
        equal(food("refund -4.50 #food"), "-4.5", "a minus sign on the number")
        equal(food("24 Dec coffee 4.50 #food"), "4.5", "a date is not the number")
        equal(food("2026-12-24 coffee 4.50 #food"), "4.5", "nor an ISO date")
        equal(food("12:30 lunch 14 #food"), "14", "nor a time")
        equal(food("3pm snack 4 #food"), "4", "nor 3pm")
        equal(food("tip 20% #food"), nil, "nor a percentage")
        equal(food("# Budget 2026 #food"), nil, "a heading gives nothing")
        equal(food("lunch = 12 + 3 #food"), "15", "a line with an answer gives its answer")
        equal(food("undefined * 2 km + 3 kg #food"), nil, "a failed sum with two numbers gives nothing")
        equal(food("5 USD + 3 EUR #food"), "rates off", "an unknowable line makes the total unknowable")
    }

    suite("tags change nothing else") {
        equal(margin("lunch = 12 + 3 #food\nlunch * 2"), ["15", "30"], "the tag is not a unit")
        equal(last("10\n20\ncoffee 5 #food\ntotal"), "30", "a plain total ignores tagged prose, as before")
        equal(last("10\n4.50 #food\ntotal"), "10", "and a tagged bare number, as before")
        equal(last("10\n20\ntotal #food\ntotal"), "30", "a tagged total does not end the group")
        equal(margin("a 5 #x\n10\n20\n\ntotal #x\ntotal"), [nil, nil, nil, nil, "5", "30"], "nor hide the group above a gap")
        equal(margin("- 5 + 3 #food\n- [ ] 5 + 3 #food"), [nil, nil], "a tagged list item shows nothing")
        equal(last("total = 5\na 1 #food\ntotal #food"), "5", "a variable called total wins")
        equal(last("today = 5\ntoday + 3"), "8", "and today")
        equal(last("may = 5\nmay * 2"), "10", "and a month")
    }

    suite("lines that must stay blank") {
        let silent = [
            // times in sentences, and on their own
            "meet at 3:30", "3:30", "3:30 standup", "10:30 - 11:00", "10:30-11:00", "17:30-9:00", "9:00 - 17:30 office", "10:30 am",
            "9:00 to 17:30", "9:00 – 17:30", "10:30 in May", "10:00 / 11:00", "from 9:00 - 5:00", "open 9:00 - 17:00", "-1:30", "(1:30)",
            "10:30, 11:30, 12:30", "wake 6:30 + run", "12:30 * lunch",
            // ratios, scores, verses, scales
            "16:9", "4:3", "3:2", "1:50", "1:25,000", "1:50000", "won 3:2", "John 3:16", "John 3:16-18", "3:16-18", "3:16-4:02",
            "Genesis 1:01", "Psalm 23:4", "12:34:56:78", "00:1A:2B:3C", "10:30.5",
            // versions, addresses, phone numbers, links
            "1.7.2", "v2.0.1", "macOS 14.0", "192.168.1.1", "192.168.1.1:8080", "localhost:3000", "::1", "+1 (312) 847-1928", "call 555-0134",
            "https://example.com/2026/12/24/post#notes", "see www.example.com:80",
            // dates that are only dates
            "2026-12-24", "17/09/2026", "09/17/2026", "24-12-2026", "2026-12-24 dinner", "2026-12-24: dentist", "2026-12-24T10:00:00Z",
            "- 2026-12-24", "# 2026-12-24", "24 Dec", "24 Dec 2026", "Dec 24, 2026", "December 24th", "Dec 24 dentist", "24 Dec dinner at 8",
            "24-26 Dec", "24 - 26 Dec", "Dec 24-26", "24 Dec - 26 Dec", "24 Dec - 2 Jan", "24 Dec 2026 - 2 Jan 2027", "2026-12-24 - 2026-12-31",
            "24 Dec - Mum's birthday", "24 Dec - birthday", "24 Dec - 5 guests", "24 Dec to 26 Dec", "20% off 25 Dec", "May 2026", "5 May",
            "24/12/2026 - 26/12/2026", "by 5 March", "2026-12-24-notes", "31 Feb",
            // day words
            "today", "Today", "Tomorrow", "yesterday", "today:", "# Today", "(today)", "- today", "today - gym", "today - 5 things",
            "tomorrow - 3 calls", "Today - 24 Dec", "today = great", "days", "days until", "days until launch", "3 days until 25 Dec",
            "days since the move", "days until 25 Dec party", "5 days", "until 25 Dec",
            // places
            "lunch at 3pm in Tokyo", "3pm in Tokyo", "3pm London", "time in", "time in hand", "time in lieu", "time in a bottle", "in Tokyo",
            "London to Tokyo", "3pm call with London", "flight 15:30 London to Tokyo gate 4", "first time in Tokyo",
            // hashtags, headings, reminders, timers, lists
            "#food", "coffee 4.50 #food", "# Trip #travel", "## Week 52 #work", "4.50 #food", "#1 priority", "issue #25", "C# 8",
            "total cost #food", "the total #food", "total #food #travel",
            "remind 3pm", "remind tomorrow 9am", "remind in 20 minutes", "remind fri at 10:30", "remind 24 Dec 10:30", "5m timer", "timer 1:30",
            "pomodoro 25/5", "- 1:30", "- [ ] 1:30", "- [ ] 1:30 + 0:45", "- 1:30 + 0:45", "- [ ] call mum 3:30", "- [ ] days until 25 Dec",
            "- [ ] time in Tokyo", "- [x] 3pm IST in New York", "- [ ] today + 3 days", "1. 1:30 + 0:45", "- prev", "- [ ] prev",
            // prose with the new words in it
            "prev", "previous 5", "see prev note", "prev week 5", "march 4 the cause", "may 5 people come", "dec 5 km",
            "days since I last ran: 4", "noon", "midnight snack", "noon to midnight", "sat 24 Dec", "5 to 9",
        ]
        // Each on its own, then again below a result, a tag and an amount, so
        // there is something for `prev` or a total to pick up by mistake.
        for line in silent {
            equal(last(line), nil, line)
            if !line.contains("prev"), line != "total #food" {
                equal(last("5 + 5\n" + line), nil, "\(line), under a result")
            }
        }
    }

    suite("sums that look like dates or times still work") {
        equal(last("2026 - 12 - 24"), "1990", "spaces make it a subtraction")
        equal(last("10/5/2"), "1", "a short year is division")
        equal(last("2500-10-20"), "2470", "2500 is not a year anyone means")
        equal(last("99-10-20"), "69", "nor 99")
        equal(last("2000-10-4"), "1986", "ISO dates have two-digit days")
        equal(last("100/20/2000"), "0.0025", "no day 100")
        equal(last("5 sec + 1 min"), "65 sec", "seconds are not a currency")
        equal(last("5 hours to min"), "300 min", "spelled-out units convert, as the README says")
    }
}
