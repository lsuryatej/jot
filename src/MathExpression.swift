import Foundation

/// A recursive-descent parser and evaluator for inline math.
///
/// The document is re-evaluated top to bottom on every keystroke rather than
/// tracked with a dependency graph: notes are at most a few hundred lines, and
/// a full re-evaluation removes an entire class of invalidation bugs for a
/// cost too small to measure.
enum MathExpression {

    // MARK: - Tokens

    enum Token: Equatable {
        case number(Double)
        case identifier(String)
        case op(String)     // + - * / ^ % ( ) =
        case word(String)   // "to", "of", "on", "off", "in", "as" — and anything
                             // else, which is what lets prose coexist with math
        /// A built-in function name glued to its opening paren: "sqrt(" is
        /// one `.call("sqrt")` token, lowercased, and the "(" is consumed with
        /// it. See `functionNames` for why the paren has to touch the name.
        case call(String)
        /// "1:30" or "1:30:15".
        case duration(seconds: Double, showsSeconds: Bool)
        /// A date written in digits. "24 Dec" is put together by the parser.
        case date(DateLiteral)
    }

    static func tokenize(_ line: String) -> [Token] {
        var tokens: [Token] = []
        let scalars = Array(line.unicodeScalars)
        var i = 0

        // One entry per "(" still open, true when that paren belongs to a
        // function call. A comma only becomes an argument separator when the
        // innermost open paren is a call's, so "max((1 + 2), 3)" splits at
        // the outer comma, and every line without a call tokenizes exactly as
        // it always has: commas outside calls are still dropped as prose
        // punctuation, which the existing grouping tests depend on.
        var parenIsCall: [Bool] = []

        // ASCII answers directly; only other scalars pay for the Unicode
        // property and CharacterSet lookups. Those lookups were most of the
        // cost of evaluating a long note on every keystroke, and nearly every
        // character typed is ASCII. Same answers either way.
        func isDigit(_ c: Unicode.Scalar) -> Bool {
            if c.isASCII { return c.value >= 48 && c.value <= 57 }
            return c.properties.numericType == .decimal
        }
        func isIdentifierStart(_ c: Unicode.Scalar) -> Bool {
            if c.isASCII { return (c.value | 0x20) >= 97 && (c.value | 0x20) <= 122 || c == "_" }
            return CharacterSet.letters.contains(c)
        }
        func isIdentifierContinuing(_ c: Unicode.Scalar) -> Bool {
            if c.isASCII { return isIdentifierStart(c) || (c.value >= 48 && c.value <= 57) }
            return CharacterSet.alphanumerics.contains(c)
        }

        while i < scalars.count {
            let c = scalars[i]

            if c == " " || c == "\t" || (!c.isASCII && CharacterSet.whitespaces.contains(c)) {
                i += 1
                continue
            }

            // Before plain numbers, so 2026-12-24 is never a subtraction and
            // 1:30 is never two numbers.
            if isDigit(c), let found = DateMath.scan(scalars, at: i, insideCall: parenIsCall.last == true) {
                tokens.append(found.token)
                i = found.end
                continue
            }

            // A leading "$" prices the number that follows: "$50" tokenizes as
            // the number 50 followed by a "usd" unit, the same shape parsePrimary
            // expects for "50 usd" — a unit tag after its number, not before.
            var pricedByDollar = false
            var scanStart = i
            if c == "$", i + 1 < scalars.count, isDigit(scalars[i + 1]) {
                pricedByDollar = true
                scanStart = i + 1
            }

            if isDigit(scalars[scanStart]) || (scalars[scanStart] == "." && scanStart + 1 < scalars.count && isDigit(scalars[scanStart + 1])) {
                var end = scanStart
                while end < scalars.count, isDigit(scalars[end]) { end += 1 }

                // Thousands grouping: consume repeated ",DDD" groups, each
                // exactly three digits, so "1,234,567" reads as one number
                // rather than stopping after the first group.
                while end < scalars.count, scalars[end] == "," {
                    let g2 = end + 3
                    guard g2 < scalars.count,
                          isDigit(scalars[end + 1]), isDigit(scalars[end + 2]), isDigit(scalars[g2]),
                          !(g2 + 1 < scalars.count && isDigit(scalars[g2 + 1]))
                    else { break }
                    end = g2 + 1
                }

                if end < scalars.count, scalars[end] == "." {
                    end += 1
                    while end < scalars.count, isDigit(scalars[end]) { end += 1 }
                }

                let raw = String(String.UnicodeScalarView(scalars[scanStart..<end])).replacingOccurrences(of: ",", with: "")
                if let value = Double(raw) {
                    tokens.append(.number(value))
                    if pricedByDollar { tokens.append(.identifier("usd")) }
                }
                i = end
                continue
            }

            if c == "%" {
                tokens.append(.op("%"))
                i += 1
                continue
            }

            if isIdentifierStart(c) {
                var end = i + 1
                while end < scalars.count, isIdentifierContinuing(scalars[end]) { end += 1 }
                let word = String(String.UnicodeScalarView(scalars[i..<end]))
                if Self.functionNames.contains(word.lowercased()), end < scalars.count, scalars[end] == "(" {
                    tokens.append(.call(word.lowercased()))
                    parenIsCall.append(true)
                    i = end + 1
                    continue
                }
                if Self.operatorWords.contains(word.lowercased()) {
                    tokens.append(.word(word.lowercased()))
                } else {
                    tokens.append(.identifier(word))
                }
                i = end
                continue
            }

            if "+-*/^()=".unicodeScalars.contains(c) {
                if c == "(" { parenIsCall.append(false) }
                if c == ")", !parenIsCall.isEmpty { parenIsCall.removeLast() }
                tokens.append(.op(String(c)))
                i += 1
                continue
            }

            // Argument separator. The thousands-grouping scan above runs first
            // and swallows any comma that sits between digits in a clean
            // three-digit group, so by the time a comma reaches here it is
            // known not to be grouping. That makes the rule the tokenizer's
            // existing one rather than a second, competing reading:
            //   max(1,234)   = 1234  (",234" is a group: one argument)
            //   max(1, 234)  = 234   (the space breaks the group: two)
            //   max(1,2)     = 2     (",2" is not a three-digit group: two)
            //   max(1,2345)  = 2345  (four digits is not a group either)
            // Grouping wins without a space because "1,234" already means one
            // thousand two hundred thirty-four everywhere else in a note.
            if c == ",", parenIsCall.last == true {
                tokens.append(.op(","))
                i += 1
                continue
            }

            // Anything else (punctuation, emoji, other scripts) is prose noise.
            i += 1
        }

        return tokens
    }

    /// Words with grammatical meaning to the parser, lowercase.
    private static let operatorWords: Set<String> = ["to", "of", "on", "off", "in", "as", "plus", "minus"]

    /// Built-in functions, lowercase.
    ///
    /// A name only counts as a function when "(" follows it with nothing in
    /// between, not even a space. Prose is full of these words: "round trip",
    /// "max effort", "log (see below)", "min (2 people)". Allowing a space
    /// would turn that last one into a call returning "2 people" in the
    /// margin, because "2 people" is a number with a unit tag as far as the
    /// parser knows. Gluing the paren to the name is how people write a call
    /// on purpose, and nobody writes "max(" by accident. "min" doubles as the
    /// minutes unit, which this also keeps apart: "5 min" is a unit,
    /// "min(5, 3)" is a call.
    static let functionNames: Set<String> = ["sqrt", "abs", "round", "floor", "ceil", "ln", "log", "min", "max"]

    // MARK: - AST

    indirect enum Node {
        case number(Double, unit: String?)
        case variable(String)
        case assignment(name: String, value: Node)
        case binary(String, Node, Node)
        case percentOf(Node, Node)          // "20% of 50"
        case percentAdjust(Node, Node, add: Bool) // "50 + 20%", "50 - 20%", "20% on/off 50"
        case convert(Node, to: String)
        case negate(Node)
        case call(String, [Node])           // "sqrt(16)", "max(1, 7, 3)"
        case date(DateLiteral)              // "24 Dec 2026"
        case dayWord(String)                // "today"
        case dayCount(Node, until: Bool)    // "days until 25 Dec", "days since ..."
        case span(Node, Node)               // a line that is only "date - date" or "time - time"
        case zone(ZoneQuery)                // "3pm IST in New York"
    }

    // MARK: - Parsing

    /// A line with no operator, no assignment, and no conversion is prose, even
    /// if it starts with a number — "5 apples" does not evaluate. A bare
    /// variable reference ("x" on its own line, previously assigned) is the one
    /// exception: it is a single token but a deliberate lookup, not incidental
    /// prose, so it is allowed through. That includes the constant `pi`, which
    /// is resolved at evaluation time so a variable named pi can shadow it.
    static func parse(_ line: String) -> Node? { reading(of: line).node }

    static func parseUncached(_ line: String) -> Node? { Reading(line).node }

    /// Everything a line's own text says, before any variable, clock or
    /// currency rate comes into it.
    ///
    /// Kept per line. Every keystroke re-evaluates the whole note (variables
    /// carry down it), but almost every line's text is the same as a keystroke
    /// ago, and re-reading 3,000 unchanged lines was most of what typing cost
    /// in a long note. Evaluation still runs fresh every time, which is why
    /// nothing in here may depend on today's date or the user's region.
    final class Reading {
        let isBlank: Bool
        /// Set when the line is only `total`, `avg` and so on.
        let aggregate: String?
        /// Set when it is that and one tag: `total #food`.
        let taggedAggregate: (word: String, tag: String)?
        let node: Node?
        /// The amount a line that is nothing else gives a total.
        let quantity: Value?
        /// A time standing alone or just given a name. It may be a time of day
        /// rather than an amount, so it only joins a total made of times.
        let isBareDuration: Bool
        let usesPrev: Bool
        let clockUse: ClockUse
        /// The tags whose totals this line belongs to, lowercase.
        let tags: [String]
        /// Tagged, and an item in a list: it counts, but shows nothing.
        let isTaggedListItem: Bool
        /// What a tagged line gives when it has no answer of its own.
        let taggedAmount: Value?

        init(_ line: String) {
            isBlank = line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            aggregate = isBlank ? nil : aggregateWord(in: line)

            let found = MathTags.scan(line)
            var text = line
            var listItem = false
            if let found {
                text = found.text
                if let body = MathTags.listItemBody(text) { text = body; listItem = true }
            }
            let isHeading = found != nil && MathTags.isHeading(line)
            tags = isHeading ? [] : found?.tags ?? []
            isTaggedListItem = listItem
            if let found, found.tags.count == 1, !listItem, !isHeading, let word = aggregateWord(in: text) {
                taggedAggregate = (word, found.tags[0])
            } else {
                taggedAggregate = nil
            }

            let tokens = tokenize(text)
            let parsed = MathExpression.parse(tokens, in: text)
            node = parsed.node
            clockUse = parsed.clockUse
            usesPrev = parsed.node != nil && tokens.contains { if case .identifier(let name) = $0 { return name.lowercased() == "prev" } else { return false } }
            quantity = parsed.node == nil && found == nil ? MathExpression.bareQuantity(line, tokens: tokens) : nil
            taggedAmount = tags.isEmpty ? nil : MathTags.amount(in: tokens, of: text)

            if case .assignment(_, .number(_, let unit)) = parsed.node, MathMarker.isDuration(unit) {
                isBareDuration = true
            } else {
                isBareDuration = MathMarker.isDuration(quantity?.unit)
            }
        }
    }

    /// NSCache is thread-safe and evicts on its own.
    private static let readings: NSCache<NSString, Reading> = { let c = NSCache<NSString, Reading>(); c.countLimit = 20_000; return c }()

    private static func reading(of line: String) -> Reading {
        let key = line as NSString
        if let hit = readings.object(forKey: key) { return hit }
        let reading = Reading(line)
        readings.setObject(reading, forKey: key)
        return reading
    }

    private static func parse(_ tokens: [Token], in line: String) -> (node: Node?, clockUse: ClockUse) {
        guard !tokens.isEmpty else { return (nil, .none) }

        if tokens.count == 1, case .identifier(let name) = tokens[0] {
            return (.variable(name), .none)
        }
        if let query = ZoneQuery.parse(tokens) {
            return (.zone(query), query.clock == nil ? .minute : .hour)
        }

        var parser = Parser(tokens: tokens)
        guard var node = parser.parseAssignmentOrExpression(), parser.isAtEnd else { return (nil, .none) }

        // A bare number/identifier with nothing else attached parsed
        // successfully but carries no operator — reject it as prose too.
        guard nodeHasOperator(node) else { return (nil, .none) }

        if parser.readsDatesOrTimes {
            // "- 1:30" is an item in a list, not minus an hour and a half.
            let body = line.drop { $0 == " " || $0 == "\t" }
            if body.first == "-", let next = body.dropFirst().first, next == " " || next == "\t" { return (nil, .none) }

            // The sign, not the word: "9:00 minus 1:30" can only be a sum.
            if case .binary("-", let from, let to) = node, tokens.contains(.op("-")), isDateOrTime(from), isDateOrTime(to) {
                if case .number = from, unspacedDash(in: line) { return (nil, .none) }
                node = .span(from, to)
            }
        }
        return (node, parser.clockUse)
    }

    private static func isDateOrTime(_ node: Node) -> Bool {
        switch node {
        case .date, .dayWord: return true
        case .number(_, let unit): return MathMarker.isDuration(unit)
        default: return false
        }
    }

    /// "9:00-5:00" is opening hours. "17:30 - 9:00" may be a sum.
    private static func unspacedDash(in line: String) -> Bool {
        guard let dash = line.firstIndex(of: "-"), dash > line.startIndex else { return false }
        let after = line.index(after: dash)
        return line[line.index(before: dash)].isNumber && after < line.endIndex && line[after].isNumber
    }

    private static func nodeHasOperator(_ node: Node) -> Bool {
        switch node {
        case .number, .variable, .date, .dayWord: return false
        case .negate(let inner): return !isDateOrTime(inner)
        default: return true
        }
    }

    private struct Parser {
        let tokens: [Token]
        var index = 0

        /// How many nested groupings the parser will descend through before
        /// giving up on the line.
        ///
        /// Recursive descent has no stack of its own, so a line like 4000 open
        /// parens (or 4000 leading minus signs) used to recurse until the real
        /// stack ran out and the process died with SIGSEGV. That is reachable
        /// by an ordinary paste, since every line is reparsed on every
        /// keystroke.
        ///
        /// One level of nesting costs eight frames here (expression through
        /// primary), and the observed crash threshold on the main thread's 8MB
        /// stack sits between 2000 and 3000 levels, so a level runs roughly
        /// 3KB. 256 levels is therefore under a megabyte of stack, an order of
        /// magnitude clear of the limit, while being far more nesting than any
        /// expression a person writes by hand. Past it the line just fails to
        /// parse, which is what every other unparseable line already does: no
        /// result is drawn, and the text is left exactly as typed.
        static let maxDepth = 256

        /// Nesting levels currently open. Every production that recurses on
        /// itself counts against it: parenthesised groups, unary minus, the
        /// right-associative "^", and the target of a percent "of" phrase.
        var depth = 0

        /// What the line turned out to hold, noted while parsing it.
        var clockUse = ClockUse.none
        var readsDatesOrTimes = false

        var isAtEnd: Bool { index >= tokens.count }
        var current: Token? { index < tokens.count ? tokens[index] : nil }

        mutating func advance() -> Token? {
            guard let token = current else { return nil }
            index += 1
            return token
        }

        mutating func match(_ token: Token) -> Bool {
            guard current == token else { return false }
            index += 1
            return true
        }

        // assignment := identifier "=" expression | expression
        mutating func parseAssignmentOrExpression() -> Node? {
            if case .identifier(let name) = current,
               index + 1 < tokens.count, tokens[index + 1] == .op("=") {
                index += 2
                guard let value = parseConversion() else { return nil }
                return .assignment(name: name, value: value)
            }
            return parseConversion()
        }

        // conversion := additive (("to"|"in"|"as") identifier)?
        mutating func parseConversion() -> Node? {
            guard let left = parseAdditive() else { return nil }
            if case .word(let w) = current, w == "to" || w == "in" || w == "as" {
                index += 1
                guard case .identifier(let unit) = advance() else { return nil }
                return .convert(left, to: unit)
            }
            return left
        }

        /// parsePercent encodes a bare "X%" as `.binary("%", X, X)` — both
        /// operands are the same node, so either can be taken as the value.
        private static func isPercent(_ node: Node) -> Bool {
            if case .binary("%", _, _) = node { return true }
            return false
        }

        private static func percentValue(_ node: Node) -> Node {
            if case .binary("%", let value, _) = node { return value }
            return node
        }

        // additive := multiplicative (("+"|"-"|"plus"|"minus"|percentPhrase) multiplicative)*
        mutating func parseAdditive() -> Node? {
            guard var left = parseMultiplicative() else { return nil }

            while true {
                if case .word(let w) = current, w == "on" || w == "off" {
                    // "20% on 50" / "20% off 50" — `left` is the percentage
                    // that was just parsed, and the operand follows the word.
                    index += 1
                    guard let right = parseMultiplicative() else { return nil }
                    left = .percentAdjust(Self.percentValue(left), right, add: w == "on")
                    continue
                }

                let isAdd = match(.op("+")) || match(.word("plus"))
                let isSub = !isAdd && (match(.op("-")) || match(.word("minus")))
                guard isAdd || isSub else { break }

                guard let right = parseMultiplicative() else { return nil }

                // "50 + 20%" only reduces to base-plus-a-fraction when the left
                // side is a plain amount. "10% + 20%" is two percentages added
                // directly (30%), not 10% grown by another 20% of itself, so
                // that case falls through to an ordinary binary op — apply()
                // already knows how to add two %-tagged values.
                if Self.isPercent(right), !Self.isPercent(left) {
                    left = .percentAdjust(Self.percentValue(right), left, add: isAdd)
                } else {
                    left = .binary(isAdd ? "+" : "-", left, right)
                }
            }
            return left
        }

        // multiplicative := unary (("*"|"/") unary)*
        mutating func parseMultiplicative() -> Node? {
            guard var left = parseUnary() else { return nil }
            while true {
                let isMul = match(.op("*"))
                let isDiv = !isMul && match(.op("/"))
                guard isMul || isDiv else { break }
                guard let right = parseUnary() else { return nil }
                left = .binary(isMul ? "*" : "/", left, right)
            }
            return left
        }

        // unary := "-" unary | power
        mutating func parseUnary() -> Node? {
            if match(.op("-")) {
                guard depth < Self.maxDepth else { return nil }
                depth += 1
                defer { depth -= 1 }
                guard let operand = parseUnary() else { return nil }
                return .negate(operand)
            }
            return parsePower()
        }

        // power := percent ("^" unary)?
        mutating func parsePower() -> Node? {
            guard let left = parsePercent() else { return nil }
            if match(.op("^")) {
                guard depth < Self.maxDepth else { return nil }
                depth += 1
                defer { depth -= 1 }
                guard let right = parseUnary() else { return nil }
                return .binary("^", left, right)
            }
            return left
        }

        // percent := "X% of Y" | primary "%"?
        mutating func parsePercent() -> Node? {
            guard let left = parsePrimary() else { return nil }

            if match(.op("%")) {
                if case .word("of") = current {
                    index += 1
                    guard depth < Self.maxDepth else { return nil }
                    depth += 1
                    defer { depth -= 1 }
                    guard let target = parseMultiplicative() else { return nil }
                    return .percentOf(left, target)
                }
                // A bare "%" with no "of": leave a marker the additive layer
                // recognises, so "50 + 20%" can find it.
                return .binary("%", left, left)
            }
            return left
        }

        // primary := number identifier? | identifier | "(" expression ")"
        mutating func parsePrimary() -> Node? {
            switch advance() {
            case .number(let value):
                if let day = Self.dayOfMonth(value), let date = parseMonth(afterDay: day) { return date }
                if case .identifier(let unit) = current {
                    index += 1
                    return .number(value, unit: unit)
                }
                return .number(value, unit: nil)

            case .duration(let seconds, let showsSeconds):
                readsDatesOrTimes = true
                return .number(seconds, unit: showsSeconds ? MathMarker.durationWithSeconds : MathMarker.duration)

            case .date(let literal):
                readsDatesOrTimes = true
                return .date(literal)

            case .identifier(let name):
                let word = name.lowercased()
                if DateMath.dayWords[word] != nil {
                    readsDatesOrTimes = true
                    clockUse = max(clockUse, .day)
                    return .dayWord(word)
                }
                if let month = DateMath.months[word], case .number(let value) = current, let day = Self.dayOfMonth(value) {
                    index += 1
                    skipOrdinal()
                    return parseYear(month: month, day: day)
                }
                if word == "days", case .identifier(let next) = current, ["until", "since"].contains(next.lowercased()) {
                    index += 1
                    readsDatesOrTimes = true
                    clockUse = max(clockUse, .day)
                    guard depth < Self.maxDepth else { return nil }
                    depth += 1
                    defer { depth -= 1 }
                    guard let date = parsePrimary() else { return nil }
                    return .dayCount(date, until: next.lowercased() == "until")
                }
                if word == "prev" { readsDatesOrTimes = true }
                return .variable(name)

            case .op("("):
                guard depth < Self.maxDepth else { return nil }
                depth += 1
                defer { depth -= 1 }
                guard let inner = parseAssignmentOrExpression() else { return nil }
                guard match(.op(")")) else { return nil }
                return inner

            // call := name"(" conversion ("," conversion)* ")"
            //
            // Arguments are full expressions including a unit conversion, so
            // "max(1 km to m, 900 m)" works. No assignment inside an argument:
            // "max(x = 3, 2)" defining x as a side effect is not something
            // anyone means. Counted against the depth limit like any other
            // paren, since "sqrt(sqrt(sqrt(..." recurses the same way.
            case .call(let name):
                guard depth < Self.maxDepth else { return nil }
                depth += 1
                defer { depth -= 1 }
                var arguments: [Node] = []
                while true {
                    guard let argument = parseConversion() else { return nil }
                    arguments.append(argument)
                    if match(.op(",")) { continue }
                    guard match(.op(")")) else { return nil }
                    break
                }
                return .call(name, arguments)

            default:
                return nil
            }
        }

        private static func dayOfMonth(_ value: Double) -> Int? {
            value >= 1 && value <= 31 && value == value.rounded() ? Int(value) : nil
        }

        /// "24 Dec", "24th December": the month, once the day has been read.
        private mutating func parseMonth(afterDay day: Int) -> Node? {
            let start = index
            skipOrdinal()
            guard case .identifier(let name) = current, let month = DateMath.months[name.lowercased()] else {
                index = start
                return nil
            }
            index += 1
            return parseYear(month: month, day: day)
        }

        private mutating func skipOrdinal() {
            if case .identifier(let word) = current, DateMath.ordinals.contains(word.lowercased()) { index += 1 }
        }

        /// A year may follow the day and month. The lower limit is where the
        /// calendar we use begins.
        private mutating func parseYear(month: Int, day: Int) -> Node {
            readsDatesOrTimes = true
            if case .number(let year) = current, year >= 1583, year <= 9999, year == year.rounded() {
                index += 1
                return .date(.full(year: Int(year), month: month, day: day))
            }
            clockUse = max(clockUse, .day)
            return .date(.yearless(month: month, day: day))
        }
    }

    // MARK: - Evaluation

    enum EvalError: Error {
        case undefinedVariable(String)
        case unknownUnit(String)
        case incompatibleUnits(String, String)
        case divisionByZero
        /// Two different currencies met under `+` or `-` with no rate that may
        /// be used. Carries which of the two reasons applies, so the editor can
        /// say which one rather than just going blank.
        case currencyRatesUnavailable(CurrencyRates.Availability)
        /// Overflowed to infinity or NaN; shown as nothing rather than `inf`.
        case notFinite
        /// A function given something it has no answer for: the wrong number
        /// of arguments, a unit where only a pure number makes sense
        /// ("sqrt(4 km)" would need km^0.5), or a value outside its domain
        /// ("sqrt(-1)", "ln(0)"). Blank in the margin, like every error that
        /// is not about currency rates.
        case invalidArgument
    }

    /// A few failures are worth a word in the margin instead of silence: a
    /// mixed-currency sum looks like it should work, so the reason it did not
    /// goes where the number would have been. Every other failure stays blank.
    static func hint(for error: EvalError) -> String? {
        guard case .currencyRatesUnavailable(let availability) = error else { return nil }
        switch availability {
        case .ratesOff: return "rates off"
        case .noRate: return "no rates"
        case .ok: return nil
        }
    }

    /// A number, optionally tagged with the unit it is expressed in.
    struct Value: Equatable {
        var amount: Double
        var unit: String?
    }

    static func evaluate(_ node: Node, environment: inout [String: Value], context: MathContext = MathContext()) -> Result<Value, EvalError> {
        let result = evaluateNode(node, environment: &environment, context: context)
        if case .success(let value) = result, !isShowable(value) {
            return .failure(.notFinite)
        }
        return result
    }

    /// Hours and minutes are whole numbers, which a Double stops being able to
    /// tell apart long before it reaches infinity.
    private static func isShowable(_ value: Value) -> Bool {
        value.amount.isFinite && (!MathMarker.isMarker(value.unit) || abs(value.amount) < 1e14)
    }

    private static func evaluateNode(_ node: Node, environment: inout [String: Value], context: MathContext) -> Result<Value, EvalError> {
        switch node {
        case .number(let value, let unit):
            return .success(Value(amount: value, unit: unit))

        case .variable(let name):
            // The environment is checked first, so "pi = 3" followed by
            // "pi * 2" is 6: whatever the note defined wins over a built-in.
            guard let value = environment[name.lowercased()] else {
                if name.lowercased() == "pi" { return .success(Value(amount: Double.pi, unit: nil)) }
                if name.lowercased() == "prev", let value = environment[prevKey] { return .success(value) }
                return .failure(.undefinedVariable(name))
            }
            return .success(value)

        case .call(let name, let argumentNodes):
            var arguments: [Value] = []
            for argumentNode in argumentNodes {
                switch evaluate(argumentNode, environment: &environment, context: context) {
                case .success(let value): arguments.append(value)
                case .failure(let error): return .failure(error)
                }
            }
            return applyFunction(name, arguments)

        case .assignment(let name, let valueNode):
            switch evaluate(valueNode, environment: &environment, context: context) {
            case .success(let value):
                environment[name.lowercased()] = value
                return .success(value)
            case .failure(let error):
                return .failure(error)
            }

        case .negate(let inner):
            return evaluate(inner, environment: &environment, context: context).flatMap(scalable)
                .map { Value(amount: -$0.amount, unit: $0.unit) }

        case .percentOf(let percent, let target):
            return combine(percent, target, environment: &environment, context: context) { ($0, $1) }.flatMap { p, t in
                scalable(t).map { Value(amount: $0.amount * (p.amount / 100), unit: $0.unit) }
            }

        case .percentAdjust(let percent, let base, let add):
            return combine(percent, base, environment: &environment, context: context) { ($0, $1) }.flatMap { p, b in
                scalable(b).map {
                    let delta = $0.amount * (p.amount / 100)
                    return Value(amount: add ? $0.amount + delta : $0.amount - delta, unit: $0.unit)
                }
            }

        case .binary(let op, let lhs, let rhs):
            return evaluateBinary(op, lhs, rhs, environment: &environment, context: context)

        case .convert(let inner, let targetUnit):
            switch evaluate(inner, environment: &environment, context: context) {
            case .success(let value):
                return Units.convert(value, to: targetUnit)
            case .failure(let error):
                return .failure(error)
            }

        case .date(let literal):
            guard let value = DateMath.value(of: literal, context: context) else { return .failure(.invalidArgument) }
            return .success(value)

        case .dayWord(let word):
            if let value = environment[word] { return .success(value) }
            return .success(Value(amount: Double(context.today + (DateMath.dayWords[word] ?? 0)), unit: MathMarker.date))

        case .dayCount(let dateNode, let until):
            return evaluate(dateNode, environment: &environment, context: context).flatMap { date in
                guard let days = DateMath.daysBetweenToday(and: date, until: until, context: context) else { return .failure(.invalidArgument) }
                return .success(DateMath.dayCount(days))
            }

        case .span(let fromNode, let toNode):
            return combine(fromNode, toNode, environment: &environment, context: context) { ($0, $1) }.flatMap { from, to in
                // Day words can be variables holding anything.
                guard !MathMarker.isMarker(from.unit) || !DateMath.readsAsRange(from, to, context: context)
                else { return .failure(.invalidArgument) }
                return apply("-", from, to, context: context)
            }

        case .zone(let query):
            // `time` is a likely name for a variable, and "time in min" was
            // already a conversion of it.
            if query.clock == nil, environment["time"] != nil { return .failure(.invalidArgument) }
            return .success(query.evaluate(context: context))
        }
    }

    /// Passes a value through if it can be multiplied. Half of a duration is a
    /// duration, but there is no such thing as 20% of Christmas.
    private static func scalable(_ value: Value) -> Result<Value, EvalError> {
        MathMarker.isMarker(value.unit) && !MathMarker.isDuration(value.unit) ? .failure(.invalidArgument) : .success(value)
    }

    private static func combine<T>(
        _ a: Node, _ b: Node,
        environment: inout [String: Value],
        context: MathContext,
        _ body: (Value, Value) -> T
    ) -> Result<T, EvalError> {
        switch evaluate(a, environment: &environment, context: context) {
        case .failure(let error): return .failure(error)
        case .success(let av):
            switch evaluate(b, environment: &environment, context: context) {
            case .failure(let error): return .failure(error)
            case .success(let bv): return .success(body(av, bv))
            }
        }
    }

    private static func evaluateBinary(
        _ op: String, _ lhsNode: Node, _ rhsNode: Node,
        environment: inout [String: Value],
        context: MathContext
    ) -> Result<Value, EvalError> {
        // A bare "%" reaching here (no "of", consumed by neither percent
        // helper) means "X%" stood alone as a pure-percentage value. The
        // parser encodes it as .binary("%", left, left); the right side is a
        // duplicate placeholder and is not evaluated again.
        if op == "%" {
            return evaluate(lhsNode, environment: &environment, context: context)
                .flatMap { MathMarker.isMarker($0.unit) ? .failure(.invalidArgument) : .success(Value(amount: $0.amount, unit: "%")) }
        }

        return combine(lhsNode, rhsNode, environment: &environment, context: context) { ($0, $1) }
            .flatMap { apply(op, $0.0, $0.1, context: context) }
    }

    private static func apply(_ op: String, _ lhs: Value, _ rhs: Value, context: MathContext) -> Result<Value, EvalError> {
        if MathMarker.isMarker(lhs.unit) || MathMarker.isMarker(rhs.unit) {
            return applyToDatesAndTimes(op, lhs, rhs, context: context)
        }

        // Percentages behave as pure numbers in arithmetic once they reach
        // here: "10% + 20%" = 30%, but "50% * 30" collapses to a plain number.
        if lhs.unit == "%" && rhs.unit == "%" {
            return applyRaw(op, lhs.amount, rhs.amount).map { Value(amount: $0, unit: op == "*" || op == "/" ? nil : "%") }
        }
        if lhs.unit == "%" || rhs.unit == "%" {
            let percent = lhs.unit == "%" ? lhs : rhs
            let plain = lhs.unit == "%" ? rhs : lhs
            switch op {
            case "*": return .success(Value(amount: plain.amount * (percent.amount / 100), unit: plain.unit))
            case "/":
                guard percent.amount != 0 else { return .failure(.divisionByZero) }
                return .success(Value(amount: plain.amount / (percent.amount / 100), unit: plain.unit))
            default: break
            }
        }

        // Not `try? … .get()`: Swift auto-flattens a throwing call that
        // returns String?, so a reconciled-but-nil unit and an actual thrown
        // error both collapse to plain nil and become indistinguishable.
        // Switching on the Result directly keeps them apart.
        let unit: String?
        switch Units.reconcile(lhs.unit, rhs.unit) {
        case .success(let reconciled): unit = reconciled
        case .failure(let error): return .failure(error)
        }

        switch op {
        case "+", "-":
            // Adding two amounts only means anything once they are expressed in
            // the same unit. `reconcile` above establishes they share a
            // dimension and hands back the label; this converts the right side
            // into that label's unit so the amounts actually line up.
            let right: Value
            switch Units.aligned(lhs, rhs) {
            case .success(let converted): right = converted
            case .failure(let error): return .failure(error)
            }
            let amount = op == "+" ? lhs.amount + right.amount : lhs.amount - right.amount
            return .success(Value(amount: amount, unit: unit))
        case "*": return .success(Value(amount: lhs.amount * rhs.amount, unit: unit ?? rhs.unit ?? lhs.unit))
        case "/":
            guard rhs.amount != 0 else { return .failure(.divisionByZero) }
            return .success(Value(amount: lhs.amount / rhs.amount, unit: lhs.unit))
        case "^": return .success(Value(amount: pow(lhs.amount, rhs.amount), unit: nil))
        default: return .success(Value(amount: 0, unit: nil))
        }
    }

    /// Arithmetic with a date or a duration on at least one side. Only the
    /// combinations that mean something are here; the rest show nothing.
    private static func applyToDatesAndTimes(_ op: String, _ lhs: Value, _ rhs: Value, context: MathContext) -> Result<Value, EvalError> {
        let sign = op == "-" ? -1 : 1
        if MathMarker.isDate(lhs.unit) || MathMarker.isDate(rhs.unit) {
            let left = DateMath.day(of: lhs, context: context), right = DateMath.day(of: rhs, context: context)
            if op == "-", let left, let right { return .success(DateMath.dayCount(left - right)) }
            var moved: Int?
            if op == "+" || op == "-", let left, right == nil { moved = DateMath.moving(left, by: rhs, sign: sign) }
            if op == "+", let right, left == nil { moved = DateMath.moving(right, by: lhs, sign: sign) }
            guard let moved else { return .failure(.invalidArgument) }
            return .success(Value(amount: Double(moved), unit: MathMarker.date))
        }

        switch op {
        case "+", "-":
            // `aligned` turns minutes into the seconds a duration is kept in,
            // and the other way round, and refuses a plain number: 1:30 + 5
            // does not say five of what.
            return Units.aligned(lhs, rhs).map { right in
                let precise = MathMarker.isDuration(lhs.unit) && rhs.unit == MathMarker.durationWithSeconds
                return Value(amount: lhs.amount + Double(sign) * right.amount, unit: precise ? rhs.unit : lhs.unit)
            }
        case "*", "/":
            let (duration, factor) = MathMarker.isDuration(lhs.unit) ? (lhs, rhs) : (rhs, lhs)
            guard MathMarker.isDuration(duration.unit), factor.unit == nil || factor.unit == "%" else { return .failure(.invalidArgument) }
            let scale = factor.unit == "%" ? factor.amount / 100 : factor.amount
            if op == "*" { return .success(Value(amount: duration.amount * scale, unit: duration.unit)) }
            guard MathMarker.isDuration(lhs.unit) else { return .failure(.invalidArgument) }
            guard scale != 0 else { return .failure(.divisionByZero) }
            return .success(Value(amount: duration.amount / scale, unit: duration.unit))
        default:
            return .failure(.invalidArgument)
        }
    }

    // MARK: - Functions

    /// Units through functions follow one rule: a function whose answer is
    /// the same kind of quantity as its input keeps the unit, and one that
    /// changes the kind refuses it.
    ///
    /// abs, round, floor and ceil return "the same amount, tidied", so
    /// "round(2.345 km, 1)" is 2.3 km. min and max pick one of their inputs,
    /// so they keep its unit too, and they line the inputs up first through
    /// the same `Units.aligned` path `+` uses: "max(1 km, 900 m)" compares
    /// 1 km against 0.9 km rather than 1 against 900, a currency mix needs the
    /// same rate `+` would, and incompatible inputs refuse exactly where
    /// "1 km + 1 kg" does.
    ///
    /// sqrt, ln and log of a length is not a length, and this module has no
    /// way to say "km^0.5", so a unit there is refused rather than silently
    /// carried onto a number that does not have it.
    private static func applyFunction(_ name: String, _ arguments: [Value]) -> Result<Value, EvalError> {
        func single() -> Value? { arguments.count == 1 ? arguments[0] : nil }
        for argument in arguments {
            if case .failure(let error) = scalable(argument) { return .failure(error) }
        }

        switch name {
        case "sqrt":
            guard let x = single(), x.unit == nil, x.amount >= 0 else { return .failure(.invalidArgument) }
            return .success(Value(amount: x.amount.squareRoot(), unit: nil))

        case "ln", "log":
            guard let x = single(), x.unit == nil, x.amount > 0 else { return .failure(.invalidArgument) }
            return .success(Value(amount: name == "ln" ? Foundation.log(x.amount) : log10(x.amount), unit: nil))

        case "abs":
            guard let x = single() else { return .failure(.invalidArgument) }
            return .success(Value(amount: Swift.abs(x.amount), unit: x.unit))

        case "floor":
            guard let x = single() else { return .failure(.invalidArgument) }
            return .success(Value(amount: x.amount.rounded(.down), unit: x.unit))

        case "ceil":
            guard let x = single() else { return .failure(.invalidArgument) }
            return .success(Value(amount: x.amount.rounded(.up), unit: x.unit))

        case "round":
            guard arguments.count == 1 || arguments.count == 2 else { return .failure(.invalidArgument) }
            let x = arguments[0]
            guard arguments.count == 2 else {
                // Half away from zero, the way people round by hand: 2.5 is 3
                // and -2.5 is -3. Not banker's rounding, which would surprise.
                return .success(Value(amount: x.amount.rounded(.toNearestOrAwayFromZero), unit: x.unit))
            }
            let digits = arguments[1]
            // The digit count has to be a plain whole number. A unit on it
            // ("round(x, 2 km)") or a fraction ("round(x, 1.5)") has no
            // reading, and a huge one is pointless past double precision.
            guard digits.unit == nil, digits.amount == digits.amount.rounded(),
                  Swift.abs(digits.amount) <= 15
            else { return .failure(.invalidArgument) }
            return .success(Value(amount: rounded(x.amount, digits: Int(digits.amount)), unit: x.unit))

        case "min", "max":
            guard var best = arguments.first else { return .failure(.invalidArgument) }
            for next in arguments.dropFirst() {
                let unit: String?
                switch Units.reconcile(best.unit, next.unit) {
                case .success(let reconciled): unit = reconciled
                case .failure(let error): return .failure(error)
                }
                let aligned: Value
                switch Units.aligned(best, next) {
                case .success(let converted): aligned = converted
                case .failure(let error): return .failure(error)
                }
                let takesNext = name == "max" ? aligned.amount > best.amount : aligned.amount < best.amount
                best = Value(amount: takesNext ? aligned.amount : best.amount, unit: unit)
            }
            return .success(best)

        default:
            return .failure(.invalidArgument)
        }
    }

    /// Rounds to `digits` decimal places, half away from zero, on the decimal
    /// digits the person typed rather than on the binary double.
    ///
    /// The double nearest 2.345 is 2.34499999999999997..., so scaling by 100
    /// and rounding gives 2.34, which looks like a bug to anyone who typed
    /// 2.345. Swift prints a double as the shortest string that reads back to
    /// the same double, which for a typed literal is the literal itself, so
    /// rounding that string as a Decimal gives the answer a person expects.
    /// The scaled-double path stays as a fallback for the rare string Decimal
    /// cannot read.
    private static func rounded(_ amount: Double, digits: Int) -> Double {
        if var decimal = Decimal(string: "\(amount)", locale: Locale(identifier: "en_US_POSIX")) {
            var result = Decimal()
            NSDecimalRound(&result, &decimal, digits, .plain)
            return NSDecimalNumber(decimal: result).doubleValue
        }
        let scale = pow(10, Double(digits))
        return (amount * scale).rounded(.toNearestOrAwayFromZero) / scale
    }

    // MARK: - Whole-document evaluation

    /// What the margin shows for one line: an answer, or a hint in its place.
    /// `value` is the number behind an answer, nil for a hint.
    struct LineResult: Equatable {
        let text: String
        let isHint: Bool
        let value: Value?
    }

    /// The words that turn a line into a running aggregate, lowercase.
    static let aggregateWords: Set<String> = ["total", "sum", "subtotal", "average", "avg", "mean", "count"]

    /// The aggregate word a line consists of, or nil. Case-insensitive,
    /// surrounding whitespace allowed, and one optional trailing ":" or "="
    /// so a heading-style "Total:" and a calculator-style "total =" work.
    static func aggregateWord(in line: String) -> String? {
        var text = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasSuffix(":") || text.hasSuffix("=") {
            text.removeLast()
            text = text.trimmingCharacters(in: .whitespaces)
        }
        let word = text.lowercased()
        return aggregateWords.contains(word) ? word : nil
    }

    /// Evaluates a whole note, one entry per line, top to bottom, carrying
    /// variables down. This is the single pass both the margin drawing and the
    /// emphasis folding read, so the two can never disagree about which lines
    /// are math. For every line that is not an aggregate it reproduces the
    /// old per-line loop exactly: a success is the formatted value, a failure
    /// with a hint is the hint, anything else is nil.
    ///
    /// Aggregates. A line that is only `total`, `sum`, `subtotal`, `average`,
    /// `avg`, `mean` or `count` (see `aggregateWord`) summarises the block of
    /// lines directly above it:
    ///
    /// - The block is every line since the last blank line or the last
    ///   aggregate line, whichever is closer. Those two are the only things
    ///   that end it. A prose line inside the block ("groceries", a checklist
    ///   item with no math) is skipped, not a boundary, because a note like
    ///   "rent = 1200 / utilities, roughly / power = 80 / total" plainly
    ///   means both numbers. A blank line is the deliberate "new group" a
    ///   person types, and a previous total closes its group so a second
    ///   total further down covers only what came after it: subtotals stack
    ///   instead of double counting.
    /// - What gets aggregated is every line in the block that produced a
    ///   value, assignments and bare variable lookups included, plus bare
    ///   quantities (see `bareQuantity`): a line that is only "10", "$40" or
    ///   "3 km". Those still show nothing in their own margin, since a lone
    ///   number is prose to `parse` and that has to stay true for parity with
    ///   every existing note, but a column of plain numbers with "total"
    ///   under it is the single most common way anyone writes a sum, and it
    ///   has to work. Lines that failed quietly (an undefined name, km plus
    ///   kg) show nothing and count for nothing, the same as prose.
    /// - A line in the block showing a currency hint poisons sum, subtotal,
    ///   total and average: the total cannot be known without that line, and
    ///   leaving it out would be the wrong number the hint exists to prevent.
    ///   The aggregate shows the same hint instead. `count` still answers,
    ///   counting the hint line as one of the lines with something in the
    ///   margin.
    /// - sum folds the values with the same `apply("+")` that "a + b" uses,
    ///   so units behave identically: one unit keeps it, compatible units
    ///   convert into the first line's unit, currencies need a usable rate
    ///   (otherwise the "rates off" / "no rates" hint), and incompatible
    ///   units give no result. That last one is deliberately blank rather
    ///   than a hint, because a hint in the margin is clickable and opens the
    ///   currency-rate setting, which would be the wrong place to send anyone
    ///   for km plus kg.
    /// - average is that sum divided by the number of values, in the sum's
    ///   unit. count is the plain number of lines, with no unit.
    /// - A total with only blank lines between it and the numbers above
    ///   covers that group: people leave a gap before the summary line, and
    ///   a total that went blank because of it read as broken. It is still
    ///   the nearest group only, never a grand total across gaps, and a prose
    ///   line after the gap ("next week") starts a fresh, empty group.
    /// - Otherwise an empty block (nothing but prose above, or the first line
    ///   of the note) shows nothing.
    /// - Aggregate lines stacked directly under each other all describe the
    ///   same block: "total" then "avg" then "count" is how people actually
    ///   write a summary, and an avg that went blank because a total sat
    ///   between it and its numbers read as broken in the running app. The
    ///   block closes at the first ordinary line after the stack.
    /// - If the note defined a variable with the aggregate's name
    ///   ("total = 5"), the line is an ordinary lookup of that variable
    ///   instead. Someone who chose the name meant it.
    /// - A time on its own ("1:30") counts only among other times. Next to
    ///   plain numbers it is more likely a time of day, and is skipped the way
    ///   it always has been. A date is never an amount, so totals skip it.
    /// - `total #food` is about a tag, not a block: every line above it in the
    ///   note that carries the tag, blank lines or not. It takes no part in
    ///   the blocks around it. See `MathTags` for what a tagged line gives.
    /// - An aggregate's result is not stored as a variable, so a later line
    ///   cannot reference it by name (`prev` can, right under it): "total * 2" further down still means an
    ///   undefined `total`. Binding it implicitly would make every "total"
    ///   line rewrite the meaning of the lines under it, and a second total
    ///   would silently redefine the first. Name it explicitly instead
    ///   ("t = 10 + 20") when it needs reusing. It does not join the next
    ///   block either, since it is the line that closed this one.
    /// The lines of a note exactly as `enumerateSubstrings(.byLines)` sees
    /// them, which is how every caller indexes results back onto the text.
    static func lines(of text: NSString) -> [String] {
        var lines: [String] = []
        text.enumerateSubstrings(in: NSRange(location: 0, length: text.length), options: [.byLines]) { line, _, _, _ in
            lines.append(line ?? "")
        }
        return lines
    }

    static func evaluateLines(_ lines: [String], context: MathContext = MathContext()) -> [LineResult?] {
        evaluateNote(lines, context: context).results
    }

    /// The fastest-changing thing in the note, without evaluating it.
    static func clockUse(of lines: [String]) -> ClockUse {
        lines.reduce(.none) { max($0, reading(of: $1).clockUse) }
    }

    /// Whether the note's results can change while its text does not, because
    /// a line in it reads the clock.
    static func dependsOnNow(_ lines: [String]) -> Bool { clockUse(of: lines) != .none }

    /// The amounts a total covers, plus the first hint seen among them.
    private struct Group {
        var amounts: [(value: Value, isBareDuration: Bool)] = []
        var hint: String?
        var hintCount = 0
        var isEmpty: Bool { amounts.isEmpty && hintCount == 0 }

        mutating func add(_ value: Value, isBareDuration: Bool) {
            if MathMarker.isMarker(value.unit), !MathMarker.isDuration(value.unit) { return }
            amounts.append((value, isBareDuration))
        }

        mutating func add(hint text: String) {
            if hint == nil { hint = text }
            hintCount += 1
        }

        /// The values, leaving out lone times unless everything is a time.
        var values: [Value] {
            let allTimes = hintCount == 0 && amounts.allSatisfy { Units.isTime($0.value.unit) }
            return amounts.compactMap { $0.isBareDuration && !allTimes ? nil : $0.value }
        }
    }

    /// Where `prev` is kept while a line that uses it is evaluated. No note
    /// can name a variable this.
    private static let prevKey = ":prev"

    /// `evaluateLines`, along with how soon the results can go stale.
    static func evaluateNote(_ lines: [String], context: MathContext = MathContext()) -> (results: [LineResult?], clockUse: ClockUse) {
        var environment: [String: Value] = [:]
        var results: [LineResult?] = []
        results.reserveCapacity(lines.count)
        var clockUse = ClockUse.none

        // The block under construction.
        var block = Group()
        // Set by an aggregate line; the block is only cleared once an ordinary
        // line follows, so a stack of aggregates shares one block.
        var blockClosed = false
        // The group a run of blank lines just ended, for a total typed under
        // the gap. Dropped by the first non-blank line that isn't a total.
        var groupAboveGap: Group?
        var tagged: [String: Group] = [:]
        // The last thing drawn in the margin, for `prev`.
        var previous: LineResult?

        func show(_ result: LineResult?) {
            results.append(result)
            if let result { previous = result }
        }

        for line in lines {
            let reading = reading(of: line)
            if reading.clockUse > clockUse { clockUse = reading.clockUse }

            if reading.isBlank {
                if !blockClosed, !block.isEmpty { groupAboveGap = block }
                block = Group()
                blockClosed = false
                results.append(nil)
                continue
            }

            if let (word, tag) = reading.taggedAggregate, environment[word] == nil {
                show(tagged[tag].flatMap { aggregate(word, of: $0, context: context) })
                continue
            }

            if let word = reading.aggregate, environment[word] == nil {
                if block.isEmpty, let group = groupAboveGap { block = group }
                groupAboveGap = nil
                show(aggregate(word, of: block, context: context))
                blockClosed = true
                continue
            }
            groupAboveGap = nil
            if blockClosed {
                block = Group()
                blockClosed = false
            }

            // "total =" when the note has its own `total`: the lookup, same as
            // "Total:" (`parse` reads a dangling "=" as nothing).
            let node = (reading.aggregate ?? reading.taggedAggregate?.word).map(Node.variable) ?? reading.node

            var answer: Value?
            var hint: String?
            if let node {
                var usesPrev = false
                if reading.usesPrev, environment["prev"] == nil {
                    usesPrev = true
                    environment[prevKey] = previous?.value
                }
                if usesPrev, let previous, previous.isHint {
                    // Reaching past it for an older number would be a guess.
                    hint = previous.text
                } else {
                    let outcome: Result<Value, EvalError>
                    if reading.isTaggedListItem {
                        // It shows nothing, so it must not quietly define a
                        // variable either.
                        var scratch = environment
                        outcome = evaluate(node, environment: &scratch, context: context)
                    } else {
                        outcome = evaluate(node, environment: &environment, context: context)
                    }
                    switch outcome {
                    case .success(let value): answer = value
                    case .failure(let error): hint = Self.hint(for: error)
                    }
                }
            }

            for tag in reading.tags where reading.taggedAggregate == nil {
                if let hint {
                    tagged[tag, default: Group()].add(hint: hint)
                } else if let amount = answer ?? reading.taggedAmount {
                    tagged[tag, default: Group()].add(amount, isBareDuration: reading.isBareDuration || (answer == nil && MathMarker.isDuration(amount.unit)))
                }
            }
            if reading.isTaggedListItem {
                results.append(nil)
            } else if let answer {
                block.add(answer, isBareDuration: reading.isBareDuration)
                show(LineResult(text: format(answer, context: context), isHint: false, value: answer))
            } else if let hint {
                block.add(hint: hint)
                show(LineResult(text: hint, isHint: true, value: nil))
            } else {
                if let quantity = reading.quantity { block.add(quantity, isBareDuration: reading.isBareDuration) }
                results.append(nil)
            }
        }
        return (results, clockUse)
    }

    /// A line that is nothing but an amount: "10", "1,200", "$40", "3 km",
    /// "5 USD", "1:30". It counts toward an aggregate without showing a result of its
    /// own.
    ///
    /// The unit after the number has to be one the unit table knows, or a
    /// three-letter alphabetic tag, which is how `Units` already recognises a
    /// currency code. Anything else is the number in a sentence, not an
    /// amount: "5 apples" and "3pm" stay out of the total, because counting
    /// them would turn a shopping list's "2 lemons" into a price.
    static func bareQuantity(_ line: String) -> Value? { bareQuantity(line, tokens: tokenize(line)) }

    /// ISO 4217 codes, lowercased. From the OS, not the rate table, so
    /// "5 USD" counts with live rates off, while "5 red" never does.
    static let currencyCodes = Set(Locale.commonISOCurrencyCodes.map { $0.lowercased() })

    /// What a bare-quantity line may contain besides its unit's letters. The
    /// tokenizer silently drops anything else ("⭐ 5" tokenizes as "5"), so
    /// a line with other content would otherwise count without showing it.
    private static let quantityCharacters = CharacterSet(charactersIn: "0123456789.,$€£¥₹ \t").union(.letters)

    private static func bareQuantity(_ line: String, tokens: [Token]) -> Value? {
        guard let first = tokens.first, tokens.count <= 2 else { return nil }
        if case .duration(let seconds, let showsSeconds) = first {
            guard line.unicodeScalars.allSatisfy({ $0.isASCII && "0123456789: \t".unicodeScalars.contains($0) }) else { return nil }
            return Value(amount: seconds, unit: showsSeconds ? MathMarker.durationWithSeconds : MathMarker.duration)
        }
        guard line.unicodeScalars.allSatisfy(quantityCharacters.contains) else { return nil }
        switch tokens.count {
        case 1:
            if case .number(let amount) = tokens[0] { return Value(amount: amount, unit: nil) }
        case 2:
            if case .number(let amount) = tokens[0], case .identifier(let unit) = tokens[1],
               Units.countsInTotals(unit) || currencyCodes.contains(unit.lowercased()) {
                return Value(amount: amount, unit: unit)
            }
        default:
            break
        }
        return nil
    }

    private static func aggregate(_ word: String, of group: Group, context: MathContext) -> LineResult? {
        let values = group.values
        if word == "count" {
            let n = values.count + group.hintCount
            guard n > 0 else { return nil }
            let value = Value(amount: Double(n), unit: nil)
            return LineResult(text: format(value, context: context), isHint: false, value: value)
        }

        if let hint = group.hint { return LineResult(text: hint, isHint: true, value: nil) }
        guard var sum = values.first else { return nil }
        for next in values.dropFirst() {
            switch apply("+", sum, next, context: context) {
            case .success(let added): sum = added
            case .failure(let error):
                guard let hint = Self.hint(for: error) else { return nil }
                return LineResult(text: hint, isHint: true, value: nil)
            }
        }

        // Divided directly rather than through apply("/"): apply treats a
        // "%" operand specially, and an average of percentages divided by a
        // plain count must stay a percentage, not be scaled by it.
        let result = (word == "average" || word == "avg" || word == "mean")
            ? Value(amount: sum.amount / Double(values.count), unit: sum.unit)
            : sum
        guard isShowable(result) else { return nil }
        return LineResult(text: format(result, context: context), isHint: false, value: result)
    }

    /// Compact display form: trims trailing zeros, and appends the unit
    /// unless it is the internal "%" marker, which gets a bare "%" instead.
    ///
    /// Durations, dates and times of day have their own forms. The locale
    /// only decides how a date is written.
    static func format(_ value: Value, context: @autoclosure () -> MathContext = MathContext()) -> String {
        if MathMarker.isMarker(value.unit) {
            if MathMarker.isDuration(value.unit) {
                return DateMath.formatDuration(value.amount, showsSeconds: value.unit == MathMarker.durationWithSeconds)
            }
            return MathMarker.isDate(value.unit) ? DateMath.formatDate(value, locale: context().locale) : ZoneQuery.format(value)
        }

        // "%.4f" rounds on its own. Scaling by 10000 first, as this used to,
        // pushes values near 1e15 past double precision and invents digits.
        var text = String(format: "%.4f", value.amount)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        if text == "-0" { text = "0" }
        if let unit = value.unit {
            text += unit == "%" ? "%" : " \(unit)"
        }
        return text
    }

    private static func applyRaw(_ op: String, _ a: Double, _ b: Double) -> Result<Double, EvalError> {
        switch op {
        case "+": return .success(a + b)
        case "-": return .success(a - b)
        case "*": return .success(a * b)
        case "/":
            guard b != 0 else { return .failure(.divisionByZero) }
            return .success(a / b)
        default: return .success(0)
        }
    }
}
