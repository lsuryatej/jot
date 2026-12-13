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
    }

    // MARK: - Parsing

    /// A line with no operator, no assignment, and no conversion is prose, even
    /// if it starts with a number — "5 apples" does not evaluate. A bare
    /// variable reference ("x" on its own line, previously assigned) is the one
    /// exception: it is a single token but a deliberate lookup, not incidental
    /// prose, so it is allowed through. That includes the constant `pi`, which
    /// is resolved at evaluation time so a variable named pi can shadow it.
    /// Parsing depends only on a line's own text, so its result is kept per
    /// line. Every keystroke re-evaluates the whole note (variables carry
    /// down it), but almost every line's text is the same as a keystroke ago,
    /// and re-parsing 3,000 unchanged lines was most of what typing cost in a
    /// long note. Evaluation still runs fresh every time; only parsing is
    /// reused. NSCache is thread-safe and evicts on its own.
    private final class ParseBox { let node: Node?; init(_ node: Node?) { self.node = node } }
    private final class QuantityBox { let value: Value?; init(_ value: Value?) { self.value = value } }
    private static let parseCache: NSCache<NSString, ParseBox> = { let c = NSCache<NSString, ParseBox>(); c.countLimit = 20_000; return c }()
    private static let quantityCache: NSCache<NSString, QuantityBox> = { let c = NSCache<NSString, QuantityBox>(); c.countLimit = 20_000; return c }()

    static func parse(_ line: String) -> Node? {
        let key = line as NSString
        if let hit = parseCache.object(forKey: key) { return hit.node }
        let node = parseUncached(line)
        parseCache.setObject(ParseBox(node), forKey: key)
        return node
    }

    static func parseUncached(_ line: String) -> Node? {
        let tokens = tokenize(line)
        guard !tokens.isEmpty else { return nil }

        if tokens.count == 1, case .identifier(let name) = tokens[0] {
            return .variable(name)
        }

        var parser = Parser(tokens: tokens)
        guard let node = parser.parseAssignmentOrExpression(), parser.isAtEnd else { return nil }

        // A bare number/identifier with nothing else attached parsed
        // successfully but carries no operator — reject it as prose too.
        guard nodeHasOperator(node) else { return nil }
        return node
    }

    private static func nodeHasOperator(_ node: Node) -> Bool {
        switch node {
        case .number, .variable: return false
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
                if case .identifier(let unit) = current {
                    index += 1
                    return .number(value, unit: unit)
                }
                return .number(value, unit: nil)

            case .identifier(let name):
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

    static func evaluate(_ node: Node, environment: inout [String: Value]) -> Result<Value, EvalError> {
        let result = evaluateNode(node, environment: &environment)
        if case .success(let value) = result, !value.amount.isFinite {
            return .failure(.notFinite)
        }
        return result
    }

    private static func evaluateNode(_ node: Node, environment: inout [String: Value]) -> Result<Value, EvalError> {
        switch node {
        case .number(let value, let unit):
            return .success(Value(amount: value, unit: unit))

        case .variable(let name):
            // The environment is checked first, so "pi = 3" followed by
            // "pi * 2" is 6: whatever the note defined wins over a built-in.
            guard let value = environment[name.lowercased()] else {
                if name.lowercased() == "pi" { return .success(Value(amount: Double.pi, unit: nil)) }
                return .failure(.undefinedVariable(name))
            }
            return .success(value)

        case .call(let name, let argumentNodes):
            var arguments: [Value] = []
            for argumentNode in argumentNodes {
                switch evaluate(argumentNode, environment: &environment) {
                case .success(let value): arguments.append(value)
                case .failure(let error): return .failure(error)
                }
            }
            return applyFunction(name, arguments)

        case .assignment(let name, let valueNode):
            switch evaluate(valueNode, environment: &environment) {
            case .success(let value):
                environment[name.lowercased()] = value
                return .success(value)
            case .failure(let error):
                return .failure(error)
            }

        case .negate(let inner):
            return evaluate(inner, environment: &environment).map { Value(amount: -$0.amount, unit: $0.unit) }

        case .percentOf(let percent, let target):
            return combine(percent, target, environment: &environment) { p, t in
                Value(amount: t.amount * (p.amount / 100), unit: t.unit)
            }

        case .percentAdjust(let percent, let base, let add):
            return combine(percent, base, environment: &environment) { p, b in
                let delta = b.amount * (p.amount / 100)
                return Value(amount: add ? b.amount + delta : b.amount - delta, unit: b.unit)
            }

        case .binary(let op, let lhs, let rhs):
            return evaluateBinary(op, lhs, rhs, environment: &environment)

        case .convert(let inner, let targetUnit):
            switch evaluate(inner, environment: &environment) {
            case .success(let value):
                return Units.convert(value, to: targetUnit)
            case .failure(let error):
                return .failure(error)
            }
        }
    }

    private static func combine<T>(
        _ a: Node, _ b: Node,
        environment: inout [String: Value],
        _ body: (Value, Value) -> T
    ) -> Result<T, EvalError> {
        switch evaluate(a, environment: &environment) {
        case .failure(let error): return .failure(error)
        case .success(let av):
            switch evaluate(b, environment: &environment) {
            case .failure(let error): return .failure(error)
            case .success(let bv): return .success(body(av, bv))
            }
        }
    }

    private static func evaluateBinary(
        _ op: String, _ lhsNode: Node, _ rhsNode: Node,
        environment: inout [String: Value]
    ) -> Result<Value, EvalError> {
        // A bare "%" reaching here (no "of", consumed by neither percent
        // helper) means "X%" stood alone as a pure-percentage value. The
        // parser encodes it as .binary("%", left, left); the right side is a
        // duplicate placeholder and is not evaluated again.
        if op == "%" {
            return evaluate(lhsNode, environment: &environment).map { Value(amount: $0.amount, unit: "%") }
        }

        return combine(lhsNode, rhsNode, environment: &environment) { ($0, $1) }
            .flatMap { apply(op, $0.0, $0.1) }
    }

    private static func apply(_ op: String, _ lhs: Value, _ rhs: Value) -> Result<Value, EvalError> {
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
    /// - An aggregate's result is not stored as a variable, so a later line
    ///   cannot reference it by name: "total * 2" further down still means an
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

    static func evaluateLines(_ lines: [String]) -> [LineResult?] {
        var environment: [String: Value] = [:]
        var results: [LineResult?] = []
        results.reserveCapacity(lines.count)

        // The block under construction: values in order, plus the first hint
        // seen in it, if any.
        var blockValues: [Value] = []
        var blockHint: String?
        var blockHintCount = 0
        func resetBlock() {
            blockValues = []
            blockHint = nil
            blockHintCount = 0
        }
        // Set by an aggregate line; the block is only cleared once an ordinary
        // line follows, so a stack of aggregates shares one block.
        var blockClosed = false
        // The group a run of blank lines just ended, for a total typed under
        // the gap. Dropped by the first non-blank line that isn't a total.
        var groupAboveGap: (values: [Value], hint: String?, hintCount: Int)?

        for line in lines {
            if line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if !blockClosed, !blockValues.isEmpty || blockHintCount > 0 {
                    groupAboveGap = (blockValues, blockHint, blockHintCount)
                }
                resetBlock()
                blockClosed = false
                results.append(nil)
                continue
            }

            if let word = aggregateWord(in: line), environment[word] == nil {
                if blockValues.isEmpty, blockHintCount == 0, let group = groupAboveGap {
                    (blockValues, blockHint, blockHintCount) = group
                }
                groupAboveGap = nil
                results.append(aggregate(word, values: blockValues, hint: blockHint, hintCount: blockHintCount))
                blockClosed = true
                continue
            }
            groupAboveGap = nil
            if blockClosed {
                resetBlock()
                blockClosed = false
            }

            // "total =" when the note has its own `total`: the lookup, same as
            // "Total:" (`parse` reads a dangling "=" as nothing).
            let source = aggregateWord(in: line) ?? line
            guard let node = parse(source) else {
                if let quantity = bareQuantity(line) { blockValues.append(quantity) }
                results.append(nil)
                continue
            }
            switch evaluate(node, environment: &environment) {
            case .success(let value):
                blockValues.append(value)
                results.append(LineResult(text: format(value), isHint: false, value: value))
            case .failure(let error):
                if let hint = hint(for: error) {
                    if blockHint == nil { blockHint = hint }
                    blockHintCount += 1
                    results.append(LineResult(text: hint, isHint: true, value: nil))
                } else {
                    results.append(nil)
                }
            }
        }
        return results
    }

    /// A line that is nothing but an amount: "10", "1,200", "$40", "3 km",
    /// "5 USD". It counts toward an aggregate without showing a result of its
    /// own.
    ///
    /// The unit after the number has to be one the unit table knows, or a
    /// three-letter alphabetic tag, which is how `Units` already recognises a
    /// currency code. Anything else is the number in a sentence, not an
    /// amount: "5 apples" and "3pm" stay out of the total, because counting
    /// them would turn a shopping list's "2 lemons" into a price.
    static func bareQuantity(_ line: String) -> Value? {
        let key = line as NSString
        if let hit = quantityCache.object(forKey: key) { return hit.value }
        let value = bareQuantityUncached(line)
        quantityCache.setObject(QuantityBox(value), forKey: key)
        return value
    }

    /// ISO 4217 codes, lowercased. From the OS, not the rate table, so
    /// "5 USD" counts with live rates off, while "5 red" never does.
    private static let currencyCodes = Set(Locale.commonISOCurrencyCodes.map { $0.lowercased() })

    /// What a bare-quantity line may contain besides its unit's letters. The
    /// tokenizer silently drops anything else ("⭐ 5" tokenizes as "5"), so
    /// a line with other content would otherwise count without showing it.
    private static let quantityCharacters = CharacterSet(charactersIn: "0123456789.,$€£¥₹ \t").union(.letters)

    static func bareQuantityUncached(_ line: String) -> Value? {
        guard line.unicodeScalars.allSatisfy(quantityCharacters.contains) else { return nil }
        let tokens = tokenize(line)
        switch tokens.count {
        case 1:
            if case .number(let amount) = tokens[0] { return Value(amount: amount, unit: nil) }
        case 2:
            if case .number(let amount) = tokens[0], case .identifier(let unit) = tokens[1],
               Units.isKnownUnit(unit) || currencyCodes.contains(unit.lowercased()) {
                return Value(amount: amount, unit: unit)
            }
        default:
            break
        }
        return nil
    }

    private static func aggregate(_ word: String, values: [Value], hint: String?, hintCount: Int) -> LineResult? {
        if word == "count" {
            let n = values.count + hintCount
            guard n > 0 else { return nil }
            let value = Value(amount: Double(n), unit: nil)
            return LineResult(text: format(value), isHint: false, value: value)
        }

        if let hint { return LineResult(text: hint, isHint: true, value: nil) }
        guard var sum = values.first else { return nil }
        for next in values.dropFirst() {
            switch apply("+", sum, next) {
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
        guard result.amount.isFinite else { return nil }
        return LineResult(text: format(result), isHint: false, value: result)
    }

    /// Compact display form: trims trailing zeros, and appends the unit
    /// unless it is the internal "%" marker, which gets a bare "%" instead.
    static func format(_ value: Value) -> String {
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
