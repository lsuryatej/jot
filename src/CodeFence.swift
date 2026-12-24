import Foundation

/// A fenced code block: ```` ``` ```` or `~~~` on a line of its own, down to a
/// matching line.
///
/// Free of AppKit so every rule is covered by tests, and so anything that
/// reads a note (timers, reminders, math) can ask for the text with its code
/// blanked out instead of learning the syntax itself. See `masked(_:)`.
///
/// The rules are Markdown's, with two differences:
/// - A fence that is never closed is ordinary text. Markdown runs it to the
///   end of the document, which would restyle the rest of a note the moment
///   three backticks were typed.
/// - For the same reason, an opening line followed by another opening line
///   that names a language was never closed: typing ```` ``` ```` above an
///   existing ```` ```swift ```` block leaves that block as it was. To write
///   a fence inside a fence, make the outer one longer, as Markdown asks too.
///
/// Fences may be indented by any amount, since they are often inside a list.
struct CodeFence: Equatable {
    /// The whole block, from the start of the opening line to the end of the
    /// closing line, without the closing line's own line break.
    let range: NSRange
    /// The lines between the two markers, line breaks included. Empty when
    /// there are none.
    let contentRange: NSRange
    /// The first word after the opening marker, lowercased: `swift`. Empty
    /// when none was given.
    let language: String

    /// Whether a caret at `location` is in the block, its two marker lines
    /// and the very ends of them included.
    func touches(_ location: Int) -> Bool {
        location >= range.location && location <= NSMaxRange(range)
    }

    // MARK: - Finding

    /// Every closed fence in `text`, top to bottom. They never overlap.
    static func fences(in text: NSString) -> [CodeFence] {
        let delimiters = delimiters(in: text)
        guard delimiters.count > 1 else { return [] }
        var result: [CodeFence] = []
        var index = 0
        while index < delimiters.count {
            let opening = delimiters[index]
            var closing: Int?
            for candidate in (index + 1)..<max(index + 1, delimiters.count) {
                let line = delimiters[candidate]
                guard line.marker == opening.marker, line.count >= opening.count else { continue }
                if line.info.length == 0 { closing = candidate }
                break
            }
            guard let closing else {
                index += 1
                continue
            }
            let end = delimiters[closing]
            result.append(CodeFence(
                range: NSRange(location: opening.start, length: end.end - opening.start),
                contentRange: NSRange(location: opening.next, length: end.start - opening.next),
                language: language(from: text.substring(with: opening.info))
            ))
            index = closing + 1
        }
        return result
    }

    /// Whether `line` could open or close a fence.
    static func isDelimiter(_ line: String) -> Bool {
        !delimiters(in: line as NSString).isEmpty
    }

    /// Whether a line starting at `location` comes after an opening line that
    /// nothing has closed yet: code still being typed.
    static func isBelowOpenFence(_ location: Int, in text: NSString) -> Bool {
        let above = text.substring(to: min(max(0, location), text.length))
        guard isDelimiterPossible(above) else { return false }
        return ["`", "~"].contains { marker in
            // Close it for them, and see whether that made a fence.
            let closer = String(repeating: marker, count: 1000)
            let closed = above + "\n" + closer
            return fences(in: closed as NSString).last.map { NSMaxRange($0.range) == (closed as NSString).length } ?? false
        }
    }

    /// The numbers, from 0, of the lines of `text` inside a closed fence,
    /// markers included. Lines as `components(separatedBy: "\n")` counts
    /// them, for the list code, which works on such arrays.
    static func fencedLines(in text: String) -> Set<Int> {
        guard isDelimiterPossible(text) else { return [] }
        let ns = text as NSString
        let fences = fences(in: ns)
        guard !fences.isEmpty else { return [] }
        var lines = Set<Int>()
        var start = 0
        for (index, line) in text.components(separatedBy: "\n").enumerated() {
            if fences.contains(where: { start >= $0.range.location && start <= NSMaxRange($0.range) }) { lines.insert(index) }
            start += line.utf16.count + 1
        }
        return lines
    }

    // MARK: - Blanking out

    /// `text` with every closed fence, markers included, replaced by spaces.
    ///
    /// Same length in UTF-16 units and the same line breaks in the same
    /// places, so a line number or a range found in the result is right in
    /// `text` too. A note without fences comes back as it is.
    static func masked(_ text: String) -> String {
        guard isDelimiterPossible(text) else { return text }
        let ns = text as NSString
        let fences = fences(in: ns)
        return fences.isEmpty ? text : masked(ns, fences: fences) as String
    }

    /// The same, for a caller that already has the fences.
    static func masked(_ text: NSString, fences: [CodeFence]) -> NSString {
        guard !fences.isEmpty else { return text }
        var units = [unichar](repeating: 0, count: text.length)
        text.getCharacters(&units, range: NSRange(location: 0, length: text.length))
        for fence in fences {
            for index in fence.range.location..<NSMaxRange(fence.range) where !isLineBreak(units[index]) {
                units[index] = space
            }
        }
        return NSString(characters: units, length: units.count)
    }

    private static func isDelimiterPossible(_ text: String) -> Bool {
        text.contains("```") || text.contains("~~~")
    }

    // MARK: - Scanning

    /// A line that starts with three or more backticks or tildes.
    private struct Delimiter {
        let marker: unichar
        let count: Int
        /// The line, and where the next one starts.
        let start: Int, end: Int, next: Int
        /// What follows the marker, trimmed. A closing line has nothing.
        let info: NSRange
    }

    private static let space: unichar = 0x20
    private static let tab: unichar = 0x09
    private static let backtick: unichar = 0x60
    private static let tilde: unichar = 0x7E

    /// What `NSString.lineRange(for:)` breaks lines at, which is what the
    /// editor counts lines by.
    static func isLineBreak(_ unit: unichar) -> Bool {
        if unit > 0x0D, unit < 0x85 { return false }
        return unit == 0x0A || unit == 0x0D || unit == 0x85 || unit == 0x2028 || unit == 0x2029
    }

    /// Read out of the note's characters in one pass: this runs on every
    /// keystroke, over the whole note.
    private static func delimiters(in text: NSString) -> [Delimiter] {
        let length = text.length
        guard length > 2 else { return [] }
        var units = [unichar](repeating: 0, count: length)
        text.getCharacters(&units, range: NSRange(location: 0, length: length))
        return units.withUnsafeBufferPointer { units in
            var found: [Delimiter] = []
            var index = 0
            while index < length {
                let start = index
                while index < length, units[index] == space || units[index] == tab { index += 1 }
                var marker: unichar = 0
                var count = 0
                if index < length, units[index] == backtick || units[index] == tilde {
                    marker = units[index]
                    while index < length, units[index] == marker { index += 1; count += 1 }
                }
                let afterMarker = index
                var hasBacktick = false
                while index < length, !isLineBreak(units[index]) {
                    if units[index] == backtick { hasBacktick = true }
                    index += 1
                }
                let end = index
                if index < length {
                    index += units[index] == 0x0D && index + 1 < length && units[index + 1] == 0x0A ? 2 : 1
                }
                // ```` ```this``` ```` on one line is inline code, not a fence.
                guard count >= 3, marker == tilde || !hasBacktick else { continue }
                var low = afterMarker, high = end
                while low < high, units[low] == space || units[low] == tab { low += 1 }
                while high > low, units[high - 1] == space || units[high - 1] == tab { high -= 1 }
                found.append(Delimiter(
                    marker: marker, count: count, start: start, end: end, next: index,
                    info: NSRange(location: low, length: high - low)
                ))
            }
            return found
        }
    }

    /// `swift` out of `Swift title="x"`, `{.swift}` or `swift,linenos`.
    private static func language(from info: String) -> String {
        info.lowercased()
            .split(whereSeparator: { " \t{},:=".contains($0) })
            .first
            .map { $0.hasPrefix(".") ? String($0.dropFirst()) : String($0) } ?? ""
    }
}
