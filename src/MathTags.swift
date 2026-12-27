import Foundation

/// Tags on math lines: `coffee 4.50 #food`, then `total #food`.
///
/// What a tagged line gives its tag:
/// - its answer, if it shows one (`lunch = 12 + 3 #food` gives 15);
/// - otherwise the one plain number in it, with the unit right after it. No
///   number, or more than one, gives nothing: there is no telling which.
///
/// Dates, times and percentages are not plain numbers, so "24 Dec coffee 4.50
/// #food" and "12:30 lunch 14 #food" both work. A line whose only number is a
/// duration gives that. In a list, the marker is not part of the sum: "- 4.50
/// #food" is 4.50, not minus 4.50. A heading gives nothing.
enum MathTags {

    /// The tags on a line and the line without them, or nil if it has none.
    ///
    /// A tag is `#` and then a letter, at the start of a word. "#1", "issue
    /// #25", "C#" and a link's "#section" are not tags, nor is a heading's
    /// "# ".
    static func scan(_ line: String) -> (text: String, tags: [String])? {
        guard line.utf8.contains(UInt8(ascii: "#")) else { return nil }
        var text = "", tags: [String] = []
        var rest = line[...]
        var startsWord = true
        while let character = rest.first {
            if character == "#", startsWord, let next = rest.dropFirst().first, next.isLetter {
                let tag = rest.dropFirst().prefix { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }
                let name = tag.lowercased()
                if !tags.contains(name) { tags.append(name) }
                rest = rest[tag.endIndex...]
                startsWord = false
                continue
            }
            text.append(character)
            startsWord = character.isWhitespace
            rest = rest.dropFirst()
        }
        return tags.isEmpty ? nil : (text, tags)
    }

    static func isHeading(_ line: String) -> Bool {
        let body = line.drop { $0 == " " || $0 == "\t" }
        let hashes = body.prefix { $0 == "#" }
        return 1...6 ~= hashes.count && body.dropFirst(hashes.count).first?.isWhitespace == true
    }

    private static let listMarker = try! NSRegularExpression(pattern: "^[ \\t]*(?:-[ \\t]+(?:\\[[ xX]\\][ \\t]+)?|\\d{1,3}[.)][ \\t]+)(?=\\S)")

    /// The text after a bullet, checkbox or number, or nil if there is none.
    static func listItemBody(_ line: String) -> String? {
        let ns = line as NSString
        guard let match = listMarker.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return ns.substring(from: NSMaxRange(match.range))
    }

    /// Currency codes that are also everyday words. In a sentence they only
    /// count in capitals: "spent 40 all in" is not 40 Albanian lek.
    private static let wordsThatAreCodes: Set<String> = [
        "all", "try", "top", "cup", "mad", "bob", "cop", "pen", "gel", "sos", "mop", "rub", "ron", "ang", "bam", "dop",
    ]

    /// The one amount in a line of prose.
    static func amount(in tokens: [MathExpression.Token], of text: String) -> MathExpression.Value? {
        var numbers: [MathExpression.Value] = [], durations: [MathExpression.Value] = []
        var i = 0
        func word(_ index: Int) -> String? {
            guard index >= 0, index < tokens.count, case .identifier(let word) = tokens[index] else { return nil }
            return word
        }
        while i < tokens.count {
            defer { i += 1 }
            let next = word(i + 1)
            switch tokens[i] {
            case .duration(let seconds, let showsSeconds):
                durations.append(.init(amount: seconds, unit: showsSeconds ? MathMarker.durationWithSeconds : MathMarker.duration))
            case .number(let value):
                if i + 1 < tokens.count, tokens[i + 1] == .op("%") { continue }
                if let next = next?.lowercased(), ["am", "pm"].contains(next) { continue }
                if let after = DateMath.ordinals.contains(next?.lowercased() ?? "") ? word(i + 2) : next,
                   DateMath.months[after.lowercased()] != nil, 1...31 ~= value { continue }
                if DateMath.months[word(i - 1)?.lowercased() ?? ""] != nil, 1...31 ~= value || 1900...2199 ~= value { continue }
                let unit = next.flatMap { name -> String? in
                    if Units.isKnownUnit(name) { return name }
                    guard MathExpression.currencyCodes.contains(name.lowercased()) else { return nil }
                    return name == name.uppercased() || !wordsThatAreCodes.contains(name.lowercased()) ? name : nil
                }
                numbers.append(.init(amount: value, unit: unit))
            default: break
            }
        }
        guard numbers.count == 1 else { return numbers.isEmpty && durations.count == 1 ? durations[0] : nil }
        var amount = numbers[0]
        if hasMinusSign(text) { amount.amount = -amount.amount }
        return amount
    }

    /// "refund -4.50" is negative; "coffee - 4.50" and "coffee-4.50" are
    /// punctuation. Only asked of lines with one number in them.
    private static func hasMinusSign(_ text: String) -> Bool {
        text.range(of: "(?:^|\\s)-\\$?[0-9.]", options: .regularExpression) != nil
    }
}
