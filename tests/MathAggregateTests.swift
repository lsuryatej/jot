import Foundation

// Whole-document math: `MathExpression.evaluateLines`, the aggregate lines
// (total, sum, average, count...) it adds, and the built-in functions.

/// The margin text for each line of a note, nil where nothing is drawn.
private func margin(_ text: String) -> [String?] {
    MathExpression.evaluateLines(text.components(separatedBy: "\n")).map { $0?.text }
}

/// The margin text of the last line, which is where these tests put the line
/// under test.
private func last(_ text: String) -> String? {
    margin(text).last ?? nil
}

/// What the editor and the emphasis pass computed before `evaluateLines`
/// existed: each line parsed and evaluated in turn against one shared
/// environment. Kept here verbatim as the parity reference.
private func oldLoop(_ lines: [String]) -> [MathExpression.LineResult?] {
    var environment: [String: MathExpression.Value] = [:]
    return lines.map { line in
        guard let node = MathExpression.parse(line) else { return nil }
        switch MathExpression.evaluate(node, environment: &environment) {
        case .success(let value):
            return MathExpression.LineResult(text: MathExpression.format(value), isHint: false, value: value)
        case .failure(let error):
            guard let hint = MathExpression.hint(for: error) else { return nil }
            return MathExpression.LineResult(text: hint, isHint: true, value: nil)
        }
    }
}

func runMathAggregateTests() {
    let ratesWereEnabled = CurrencyRates.liveRatesEnabled
    defer { CurrencyRates.liveRatesEnabled = ratesWereEnabled }
    CurrencyRates.liveRatesEnabled = false

    // MARK: - Acceptance

    suite("F5 acceptance 1: total, blank-line reset, avg, count") {
        equal(margin("10\n20\ntotal"), [nil, nil, "30"],
              "10, 20, total is 30; the bare numbers still show nothing themselves")
        equal(last("10\n\n20\ntotal"), "20", "blank line resets a column of bare numbers")
        equal(last("10\n20\n60\navg"), "30", "avg of bare numbers")
        equal(last("10\n20\n60\ncount"), "3", "count of bare numbers")
        equal(last("1,200\n$40\n5\ntotal"), "1245 usd", "grouping and $ in bare amounts; the $ line lends its unit, like 5 + $40")
        equal(last("$40\n$2\ntotal"), "42 usd", "$ amounts total in usd")
        equal(last("3 km\n500 m\ntotal"), "3.5 km", "bare amounts with units")
        equal(last("5 USD\n3 USD\ntotal"), "8 USD", "bare currency amounts")
        equal(last("2 lemons\n3pm\n5 apples\ntotal"), nil, "numbers in prose are not amounts")
        equal(last("2 lemons\n4\ntotal"), "4", "only the real amount counts")
        equal(margin("10 + 0\n20 + 0\ntotal"), ["10", "20", "30"], "two result lines total to 30")
        equal(last("x = 10\ny = 20\ntotal"), "30", "assignment lines count")
        equal(last("x = 10\n\ny = 20\ntotal"), "20", "a blank line starts a new block")
        equal(last("x = 10\n   \ny = 20\ntotal"), "20", "a whitespace-only line is blank too")
        equal(last("a = 10\nb = 20\nc = 60\navg"), "30", "avg")
        equal(last("a = 10\nb = 20\nc = 60\naverage"), "30", "average")
        equal(last("a = 10\nb = 20\nc = 60\nmean"), "30", "mean")
        equal(last("a = 10\nb = 20\nc = 60\ncount"), "3", "count")
        equal(last("a = 10\nb = 20\nsum"), "30", "sum")
        equal(last("a = 10\nb = 20\nsubtotal"), "30", "subtotal")
    }

    suite("F5 acceptance 2: a variable with the aggregate's name wins") {
        equal(last("total = 5\na = 10\nb = 20\ntotal"), "5", "total refers to the variable")
        equal(last("total = 5\na = 10\nTotal:"), "5", "also spelled Total:")
        equal(last("count = 99\na = 1\ncount"), "99", "count variable")
        equal(last("a = 1\nb = 2\ntotal\ntotal = 7\ntotal"), "7",
              "defined later in the note, it takes over from that line on")
        equal(margin("a = 1\nb = 2\ntotal\ntotal = 7\ntotal"), ["1", "2", "3", "7", "7"],
              "and the earlier aggregate is unaffected")
    }

    suite("F5 acceptance 3: functions and prose safety") {
        equal(last("sqrt(16)"), "4", "sqrt(16)")
        equal(last("round(2.345, 2)"), "2.35", "round(2.345, 2) rounds the typed digits, not the binary")
        equal(last("max(1, 7, 3)"), "7", "max(1, 7, 3)")
        equal(last("round trip"), nil, "round trip is prose")
        equal(last("max effort"), nil, "max effort is prose")
        equal(last("min (2 people)"), nil, "a space before the paren keeps it prose")
        equal(last("log (see below)"), nil, "log (see below)")
        equal(last("sqrt (16)"), nil, "so the space rule is consistent for real numbers too")
    }

    // MARK: - Aggregate keyword matching

    suite("aggregate keyword spelling") {
        equal(last("a = 1\nb = 2\nTOTAL"), "3", "case-insensitive")
        equal(last("a = 1\nb = 2\n  total  "), "3", "surrounding whitespace")
        equal(last("a = 1\nb = 2\ntotal:"), "3", "trailing colon")
        equal(last("a = 1\nb = 2\n\tSum :  "), "3", "space before the colon, tab before the word")
        equal(last("a = 1\nb = 2\ntotal cost"), nil, "more words than the keyword is prose")
        equal(last("a = 1\nb = 2\nthe total"), nil, "the keyword inside a sentence is prose")
        equal(last("a = 1\nb = 2\ntotal::"), nil, "only one colon is stripped")
        equal(last("a = 1\nb = 2\ntotals"), nil, "plural is not a keyword")
        equal(MathExpression.aggregateWord(in: " Avg: "), "avg", "aggregateWord normalises")
    }

    // MARK: - Block boundaries

    suite("prose lines inside a block are skipped, not boundaries") {
        equal(last("rent = 1200\nutilities, roughly\npower = 80\ntotal"), "1280", "prose between values")
        equal(last("Groceries\nmilk = 3\n- [ ] bread\neggs = 4\ntotal"), "7", "heading and checklist prose")
        equal(last("a = 10\nundefined_name * 2\nb = 5\ntotal"), "15",
              "a line that failed quietly counts for nothing, like prose")
        equal(last("a = 10\n5 km + 3 kg\nb = 5\ntotal"), "15", "an incompatible line counts for nothing")
        equal(last("a = 4\nb = 8\nsome words\ncount"), "2", "count skips prose too")
    }

    suite("aggregate after aggregate") {
        equal(margin("a = 10\nb = 20\ntotal\nc = 5\ntotal"), ["10", "20", "30", "5", "5"],
              "the second total covers only what came after the first")
        equal(margin("a = 10\nb = 20\ntotal\naverage\ncount"), ["10", "20", "30", "15", "2"],
              "aggregates stacked under each other share the block above them")
        equal(margin("12.50\n8.25\n3\ntotal\navg"), [nil, nil, nil, "23.75", "7.9167"].map { $0 },
              "the summary the live app showed blank: total then avg over bare numbers")
        equal(last("a = 10\nb = 20\nsubtotal\nc = 1\nd = 2\nsubtotal"), "3", "subtotals stack")
    }

    suite("empty blocks show nothing") {
        equal(last("total"), nil, "first line of the note")
        equal(last("just prose\nmore prose\ntotal"), nil, "only prose above")
        equal(last("count"), nil, "count of nothing is nothing, not 0")
        equal(last("a = 1\n\nnext week\ntotal"), nil, "prose after the gap starts a fresh group")
        equal(last("1\n2\ntotal\n\ntotal"), nil, "a group already totalled isn't carried over a gap")
    }

    suite("a total under a gap covers the group above it") {
        let note = "math\n\n12\n19\n5\n\ntotal =\navg ="
        let results = MathExpression.evaluateLines(MathExpression.lines(of: note as NSString))
        equal(results[6]?.text, "36", "the note from the live app: total = under a blank line")
        equal(results[7]?.text, "12", "and the avg = stacked under it")
        equal(last("a = 1\n\ntotal"), "1", "right under a blank line")
        equal(last("a = 1\n\n\n\ntotal"), "1", "several blank lines")
        equal(last("a = 1\n\naverage"), "1", "average too")
        equal(last("1\n2\n\n3\n4\n\ntotal"), "7", "only the nearest group, never a grand total")
        equal(last("10\n20\ntotal ="), "30", "trailing = with no gap")
        equal(last("total = 5\na = 10\ntotal ="), "5", "a variable named total still wins")
    }

    suite("an aggregate is not a variable") {
        equal(last("a = 10\nb = 20\ntotal\ntotal * 2"), nil,
              "a later line cannot reference the aggregate by name")
        equal(last("a = 10\nb = 20\ntotal\nc = 1\ntotal"), "1", "and it does not join the next block")
    }

    // MARK: - Units and currency

    suite("aggregates with units") {
        equal(last("a = 5 km\nb = 3 km\ntotal"), "8 km", "same unit keeps it")
        equal(last("a = 5 km\nb = 300 m\ntotal"), "5.3 km", "compatible units convert into the first line's")
        equal(last("a = 5\nb = 3 km\ntotal"), "8 km", "unitless plus a unit takes the unit, like 5 + 3 km")
        equal(last("a = 5 km\nb = 3 kg\ntotal"), nil, "incompatible units: no result, never a wrong number")
        equal(last("a = 20 c\nb = 5 f\ntotal"), nil, "mixed temperature scales: no result")
        equal(last("a = 2 km\nb = 4 km\naverage"), "3 km", "average keeps the unit")
        equal(last("a = 5 km\nb = 3 kg\ncount"), "2", "count does not care about units")
        equal(last("a = 10%\nb = 20%\ntotal"), "30%", "percentages add like 10% + 20%")
        equal(last("a = 10%\nb = 20%\naverage"), "15%", "and average to a percentage")
    }

    suite("aggregates with currency") {
        CurrencyRates.liveRatesEnabled = false
        equal(last("a = 5 USD\nb = 3 USD\ntotal"), "8 USD", "one currency needs no rate")
        equal(margin("a = 5 USD\nb = 3 EUR\ntotal"), ["5 USD", "3 EUR", "rates off"],
              "a currency mix with rates off gives the same hint as 5 USD + 3 EUR")
        equal(MathExpression.evaluateLines(["a = 5 USD", "b = 3 EUR", "total"]).last??.isHint, true,
              "and it is marked as a hint")
        equal(last("a = 5 USD\nb = 3 EUR\ncount"), "2", "count still answers")
        equal(last("x = 5 USD + 3 EUR\nb = 2 USD\ntotal"), "rates off",
              "a hint line inside the block poisons the total")
        equal(last("x = 5 USD + 3 EUR\nb = 2 USD\ncount"), "2", "but count counts it as a line")
        equal(last("x = 5 USD + 3 EUR\n\nb = 2 USD\ntotal"), "2 USD", "a blank line clears the poison")

        CurrencyRates.liveRatesEnabled = true
        let mixed = MathExpression.evaluateLines(["a = 5 USD", "b = 3 EUR", "total"]).last ?? nil
        let typed = MathExpression.evaluateLines(["5 USD + 3 EUR"]).last ?? nil
        equal(mixed?.text, typed?.text, "with rates on, the total matches typing 5 USD + 3 EUR")
        equal(mixed?.isHint, false, "and is an answer")
        equal(last("a = 5 USD\nb = 3 ZZZ\ntotal"), "no rates", "an unknown currency has no rate")
        CurrencyRates.liveRatesEnabled = false
    }

    suite("LineResult carries the value") {
        let results = MathExpression.evaluateLines(["a = 2 km", "b = 3 km", "total", "words"])
        equal(results.count, 4, "one entry per input line")
        equal(results[2]?.value, MathExpression.Value(amount: 5, unit: "km"), "aggregate value")
        equal(results[0]?.value, MathExpression.Value(amount: 2, unit: "km"), "ordinary value")
        equal(results[3], nil, "prose is nil")
        equal(MathExpression.evaluateLines([]), [], "an empty note")
        equal(MathExpression.evaluateLines([""]), [nil], "one empty line")
    }

    // MARK: - Functions

    suite("functions: values") {
        equal(last("sqrt(2)"), "1.4142", "sqrt(2)")
        equal(last("abs(-5)"), "5", "abs")
        equal(last("round(2.5)"), "3", "round half away from zero")
        equal(last("round(-2.5)"), "-3", "negative too")
        equal(last("round(1234.5678, 1)"), "1234.6", "one digit")
        equal(last("round(1234, -2)"), "1200", "negative digits round to tens/hundreds")
        equal(last("round(0.125, 2)"), "0.13", "another binary-unfriendly half")
        equal(last("floor(2.7)"), "2", "floor")
        equal(last("floor(-2.1)"), "-3", "floor of a negative")
        equal(last("ceil(2.1)"), "3", "ceil")
        equal(last("ln(1)"), "0", "ln(1)")
        equal(last("log(1000)"), "3", "log is base 10")
        equal(last("min(4, 2, 9)"), "2", "min")
        equal(last("max(4)"), "4", "max of one")
        equal(last("min(5)"), "5", "min of one")
        equal(last("sqrt(16) + 1"), "5", "a call inside an expression")
        equal(last("2 * max(1, 3)"), "6", "after an operator")
        equal(last("sqrt(sqrt(16))"), "2", "nested calls")
        equal(last("max((1 + 2), 3 * 2)"), "6", "expressions as arguments")
        equal(last("max(1 + 2, min(10, 4))"), "4", "a nested call's comma stays its own")
        equal(last("MAX(1, 2)"), "2", "function names are case-insensitive")
        equal(last("x = 9\nsqrt(x)"), "3", "variables as arguments")
        equal(last("r = sqrt(25)\nr * 2"), "10", "a call's result assigned and reused")
    }

    suite("functions: pi") {
        equal(last("pi"), "3.1416", "pi on its own")
        equal(last("2 * pi"), "6.2832", "pi in an expression")
        equal(last("round(pi, 2)"), "3.14", "pi as an argument")
        equal(last("pi = 3\npi * 2"), "6", "a variable named pi shadows the constant")
    }

    suite("functions: domain and arity errors give no result") {
        equal(last("sqrt(-1)"), nil, "sqrt(-1)")
        equal(last("ln(0)"), nil, "ln(0)")
        equal(last("log(-5)"), nil, "log of a negative")
        equal(last("sqrt(1, 2)"), nil, "too many arguments")
        equal(last("round(1, 2, 3)"), nil, "round takes at most two")
        equal(last("round(1.5, 0.5)"), nil, "fractional digit count")
        equal(last("round(1.5, 2 km)"), nil, "digit count with a unit")
        equal(last("max()"), nil, "max of nothing")
        equal(last("sqrt()"), nil, "sqrt of nothing")
        equal(last("sqrt(16"), nil, "unclosed call")
        equal(last("max(1,)"), nil, "trailing comma")
        equal(last("sqrt(undefined_name)"), nil, "undefined argument")
    }

    suite("functions: units") {
        equal(last("sqrt(4 km)"), nil, "sqrt of a unit value is refused")
        equal(last("ln(4 km)"), nil, "ln of a unit value is refused")
        equal(last("log(100 kg)"), nil, "log of a unit value is refused")
        equal(last("abs(-3 km)"), "3 km", "abs keeps the unit")
        equal(last("round(2.345 km, 1)"), "2.3 km", "round keeps the unit")
        equal(last("floor(2.7 kg)"), "2 kg", "floor keeps the unit")
        equal(last("ceil(2.1 h)"), "3 h", "ceil keeps the unit")
        equal(last("max(2 km, 5 km)"), "5 km", "max of one unit keeps it")
        equal(last("max(1 km, 900 m)"), "1 km", "compatible units compare after converting")
        equal(last("min(1 km, 900 m)"), "0.9 km", "and come out in the first argument's unit")
        equal(last("max(1 km, 2 kg)"), nil, "incompatible units refuse")
        equal(last("max(5 USD, 3 EUR)"), "rates off", "a currency mix needs a rate, like +")
        equal(last("max(5 min, 3 min)"), "5 min", "min the unit inside max the function")
        equal(last("5 min + 3 min"), "8 min", "min as a unit is untouched")
    }

    suite("functions: commas versus thousands grouping") {
        // Grouping wins wherever the tokenizer already reads it as grouping:
        // a comma directly between digits with exactly three after it.
        equal(last("max(1,234)"), "1234", "max(1,234) is one argument, 1234")
        equal(last("max(1, 234)"), "234", "max(1, 234) is two arguments")
        equal(last("max(1,2)"), "2", "a non-three-digit group separates")
        equal(last("max(1,2345)"), "2345", "four digits is not a group")
        equal(last("max(1,234,567, 2)"), "1234567", "multiple groups, then a separator")
        equal(last("round(2.345,2)"), "2.35", "after a decimal part a comma separates")
        equal(MathExpression.tokenize("max(1, 2)"),
              [.call("max"), .number(1), .op(","), .number(2), .op(")")], "call tokens")
        equal(MathExpression.tokenize("1, 2 + 3"), [.number(1), .number(2), .op("+"), .number(3)],
              "outside a call, commas are still dropped exactly as before")
        equal(MathExpression.tokenize("(1, 2)"), [.op("("), .number(1), .number(2), .op(")")],
              "and inside plain parens too")
        equal(MathExpression.tokenize("round trip"), [.identifier("round"), .identifier("trip")],
              "a function word without its paren is an identifier")
    }

    suite("functions: nesting is bounded like parens") {
        let deep = String(repeating: "sqrt(", count: 4000) + "16" + String(repeating: ")", count: 4000)
        equal(last(deep), nil, "4000 nested calls are refused rather than crashing")
        equal(last("sqrt(sqrt(sqrt(sqrt(65536))))"), "2", "a few levels still work")
    }

    // MARK: - Parity with the old per-line loop

    suite("evaluateLines matches the old per-line loop on the existing corpus") {
        // Every input from the existing math suites (none of which use an
        // aggregate word, a function or pi), as one note, so variables carry
        // down exactly as they would in the editor.
        let corpus = [
            "just some words", "5 apples", "1200", "meeting at 3pm",
            "2 + 2", "10 - 3", "4 * 5", "10 / 4", "2 ^ 8", "(2 + 3) * 4", "-5 + 10", "10 - -5", "2 + 3 * 4",
            "1,200 + 800", "1,234,567 + 1", "0.5 + 0.25", "$50 + $25",
            "20% of 50", "10 + 20%", "200 + 10%", "100 - 50%", "10% on 200", "20% off 50", "50% * 30", "10% + 20%",
            "x = 40", "x * 3", "x", "y = x + 10", "x = 5", "x * 2",
            "undefined_name * 2",
            "1 km to m", "5 km in miles", "100 cm as m", "0 c to f", "100 c to f", "0 c to k",
            "5 km + 3 kg", "5 / 0",
            "", "budget = 5000", "budget * 1.2", "10 + 5", "just some notes", "   ",
            "50 USD to EUR",
            "5 km + 3 m", "1 kg + 500 g", "1 h + 30 min", "1 gb + 500 mb", "100 cm - 1 m", "1 mi + 1 km",
            "3 m + 5 km", "5 kilometers + 3 meters",
            "5 km + 3 km", "20 c + 5 c", "2 + 3 km", "5 km * 2",
            "1 h to min", "20 c to f", "20 c + 5 f", "20 c - 5 k",
            "5 USD + 3 EUR", "5 USD + 3 USD", "5 USD + 3 ZZZ",
            "$50", "1,2345", "weight of 50", "Rate = 10", "rate * 2", "100 - -10%",
            "a = 10", "b = a * 2", "c = b + a", "c",
            String(repeating: "(", count: 4000),
            "((((((((((2 + 3))))))))))",
            "50 usd to inr", "50 USD to INR", "1 eur to usd", "100 jpy to usd", "1 gbp to eur", "100 usd to zzz",
            "5 plus 3", "10 minus 4", "100 plus 10%", "100 MINUS 10%",
            "1, 2 + 3", "a, b = 3", "notes: 3 + 4, then 5",
        ]
        for ratesOn in [false, true] {
            CurrencyRates.liveRatesEnabled = ratesOn
            let fresh = MathExpression.evaluateLines(corpus)
            let reference = oldLoop(corpus)
            equal(fresh.count, reference.count, "same length (rates \(ratesOn ? "on" : "off"))")
            var mismatches: [String] = []
            for (index, line) in corpus.enumerated() where fresh[index] != reference[index] {
                mismatches.append("\(line.prefix(40)): \(String(describing: fresh[index]?.text)) vs \(String(describing: reference[index]?.text))")
            }
            equal(mismatches, [], "every line identical (rates \(ratesOn ? "on" : "off"))")

            // Each line on its own too, so no line's parity depends on what a
            // neighbour defined.
            var solo: [String] = []
            for line in corpus where MathExpression.evaluateLines([line]) != oldLoop([line]) {
                solo.append(String(line.prefix(40)))
            }
            equal(solo, [], "every line identical in isolation (rates \(ratesOn ? "on" : "off"))")
        }
        CurrencyRates.liveRatesEnabled = false
    }
}
