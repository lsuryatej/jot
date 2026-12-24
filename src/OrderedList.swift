import Foundation

/// One parsed ordered-list line.
struct OrderedListItem: Equatable {
    var indent: String
    var number: Int
    var body: String
    /// Range of the marker within the line, dot included, trailing space
    /// excluded — the same convention `ChecklistItem.markerRange` uses, for
    /// click hit-testing and styling.
    var markerRange: NSRange
}

/// Plain-text ordered-list parsing and rewriting.
///
/// Kept free of AppKit like `Checklist`, so every rule here is covered by
/// tests. These lists coexist with checkboxes rather than replacing them:
/// typing `1.` at the start of a line makes that line an ordered item wherever
/// it appears, no keyword required. The numbers are never renumbered behind
/// the user's back — the file keeps saying exactly what was typed — only the
/// marker Return generates next is computed here.
///
/// Numbers only. `a.` and `iv.` were list markers up to 1.7, but a letter is
/// ambiguous: `h.` then `i.` is either the ninth letter or the first numeral,
/// and Return after it guessed wrong. They are ordinary text now.
enum OrderedList {
    /// One indent level, matching `Checklist.indentUnit`.
    static let indentUnit = Checklist.indentUnit

    /// Strict on input: a number of up to four digits, then a dot, then a
    /// space and the body — or nothing at all. The space is mandatory when
    /// there is a body, exactly as markdown demands, so `3.14 is pi` stays
    /// prose and never becomes a list item.
    private static let pattern = try? NSRegularExpression(
        pattern: "^([ \\t]*)([0-9]{1,4})\\.([ \\t]+(.*))?[ \t]*$"
    )

    // MARK: - Parsing

    static func item(in line: String) -> OrderedListItem? {
        guard let pattern else { return nil }
        let ns = line as NSString
        guard let match = pattern.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else {
            return nil
        }

        let indent = ns.substring(with: match.range(at: 1))
        guard let number = Int(ns.substring(with: match.range(at: 2))) else { return nil }

        // Group 4 only exists when a separator space did; without one the
        // line was bare (`1.` at the end) and the body is simply empty.
        let bodyRange = match.range(at: 4)
        let body = bodyRange.location == NSNotFound ? "" : ns.substring(with: bodyRange)

        // The marker runs from the end of the indent through the dot.
        let markerEnd = match.range(at: 2).location + match.range(at: 2).length + 1
        let markerRange = NSRange(
            location: indent.utf16.count,
            length: markerEnd - indent.utf16.count
        )

        return OrderedListItem(
            indent: indent,
            number: number,
            body: body,
            markerRange: markerRange
        )
    }

    /// The number that follows `number`, or nil past the four digits a marker
    /// may have.
    static func number(after number: Int) -> Int? {
        number >= 9999 ? nil : number + 1
    }

    // MARK: - Return key

    /// What pressing Return at the end of an ordered-list line should do.
    enum Newline: Equatable {
        /// Text to insert at the caret: a new line carrying the next marker.
        case continueList(String)
        /// Replacement for the whole line: the item was empty, so leave the
        /// list instead of stacking empty markers.
        case exitList(String)
    }

    /// nil means "let the text view insert an ordinary newline". Mid-item
    /// splits are deliberately none of this function's business — guessing
    /// how to renumber a split would mean rewriting text the user typed, and
    /// the caller guards that case off before getting here.
    static func newline(inLine line: String) -> Newline? {
        guard let existing = item(in: line) else { return nil }

        // Return on an empty item leaves the list, the way every editor does.
        guard !existing.body.trimmingCharacters(in: .whitespaces).isEmpty else {
            return .exitList("")
        }

        guard let next = number(after: existing.number) else { return nil }
        return .continueList("\n" + existing.indent + "\(next). ")
    }
}
