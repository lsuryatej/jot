import Foundation

/// Tidying whole lines: sort, remove, trim, join, change case, duplicate and
/// move.
///
/// Kept free of AppKit like `ListMove`, whose reading of nested items and
/// numbering this shares. The text view turns the one edit returned into one
/// undo step.
///
/// The rules, stated once:
///   - a `list` or `code` keyword on the first line is never moved or changed,
///     and nothing goes above it;
///   - a list item takes the lines nested under it along;
///   - a list numbered in sequence is renumbered from its first number;
///   - a fenced code block is one piece, and its contents are left alone,
///     unless the selection is wholly inside it. Then, and in a `code` note,
///     lines are plain text;
///   - sorting happens between blank lines, headings, rules and code blocks,
///     which stay where they are, and never mixes list items with other lines.
enum LineTools {

    /// Raw values are the menu items' tags.
    enum Tool: Int, CaseIterable {
        case sortAscending = 1, sortDescending
        case removeDuplicates, removeBlankLines, trimSpaces
        case join
        case uppercase, lowercase, titleCase
        case duplicate, moveUp, moveDown
    }

    enum Outcome: Equatable {
        case edited(ListMove.Edit, message: String?)
        /// Nothing to do, with what to say about it, if anything.
        case unchanged(message: String?)
        /// The tool makes no sense here.
        case unavailable
    }

    static func apply(
        _ tool: Tool, to text: String, selection: NSRange, listKeyword: String = "list", codeKeyword: String = "code"
    ) -> Outcome {
        guard !text.isEmpty else { return .unavailable }
        let page = Page(text, listKeyword: listKeyword, codeKeyword: codeKeyword)
        switch tool {
        case .sortAscending: return page.sort(selection, descending: false)
        case .sortDescending: return page.sort(selection, descending: true)
        case .removeDuplicates: return page.removeDuplicates(selection)
        case .removeBlankLines: return page.removeBlankLines(selection)
        case .trimSpaces: return page.trimSpaces(selection)
        case .join: return page.join(selection)
        case .uppercase: return page.recase(selection) { $0.uppercased(with: .current) }
        case .lowercase: return page.recase(selection) { $0.lowercased(with: .current) }
        case .titleCase: return page.recase(selection, titleCased)
        case .duplicate: return page.duplicate(selection)
        case .moveUp: return page.move(selection, up: true)
        case .moveDown: return page.move(selection, up: false)
        }
    }

    /// `String.capitalized` makes "3rd" into "3Rd".
    static func titleCased(_ text: String) -> String {
        var result = ""
        var isInWord = false
        for character in text {
            let isWordPart = character.isLetter || character.isNumber || (isInWord && "'\u{2019}".contains(character))
            result += isInWord ? character.lowercased() : character.uppercased()
            isInWord = isWordPart
        }
        return result
    }

    // MARK: - One note, read

    /// A line of the result, and where it came from.
    private struct Row {
        var text: String
        var origin: Int
        var isCopy = false
        /// Characters taken off the front.
        var trimmed = 0
        /// Where the list number ended before, and how much longer it is now.
        var markerEnd = 0
        var markerGrowth = 0
    }

    /// The lines a tool works on.
    private struct Scope {
        var lines: ClosedRange<Int>
        /// Code: no lists, no nesting, no headings.
        var isPlain: Bool
    }

    private struct Page {
        let text: NSString
        let doc: ListMove.Document
        let lines: [ListMove.Line]
        /// What each line says, without the return a Windows line ending has.
        let texts: [String]
        let lineBreak: String
        /// For each line in a fenced block, the block's lines.
        let fences: [ClosedRange<Int>?]
        let isCode: Bool
        /// The first line that may be touched: 1 below a keyword.
        let first: Int

        init(_ string: String, listKeyword: String, codeKeyword: String) {
            text = string as NSString
            doc = ListMove.Document(string)
            lines = doc.lines
            // Only when every line has one. In a mixture they are left where they are.
            let isWindows = lines.count > 1 && lines.dropLast().allSatisfy { $0.text.hasSuffix("\r") }
            lineBreak = isWindows ? "\r\n" : "\n"
            texts = lines.map { isWindows && $0.text.hasSuffix("\r") ? String($0.text.dropLast()) : $0.text }
            isCode = CodeBlock.isCodeMode(string, keyword: codeKeyword)
            first = isCode || Checklist.isListMode(string, keyword: listKeyword) ? 1 : 0

            var fences = [ClosedRange<Int>?](repeating: nil, count: lines.count)
            if !isCode {
                var line = 0
                for fence in CodeFence.fences(in: text) {
                    while line < lines.count, lines[line].start < fence.range.location { line += 1 }
                    let opening = line
                    while line < lines.count, lines[line].start <= NSMaxRange(fence.range) { line += 1 }
                    guard line > opening else { continue }
                    for index in opening..<line { fences[index] = opening...(line - 1) }
                }
            }
            self.fences = fences
        }

        private var last: Int { lines.count - 1 }
        private func length(_ line: Int) -> Int { (texts[line] as NSString).length }

        /// The empty piece after a final newline is not a blank line to remove.
        private func isTerminator(_ line: Int) -> Bool { line == last && line > 0 && texts[line].isEmpty }

        private func isHeading(_ line: Int) -> Bool { fences[line] == nil && Heading.parse(texts[line]) != nil }

        /// `---` and the like.
        private func isRule(_ line: Int) -> Bool {
            let marks = texts[line].filter { !$0.isWhitespace }
            return marks.count >= 3 && Set(marks).count == 1 && "-*_=~".contains(marks.first!)
        }

        /// Stays put when the lines around it are sorted.
        private func isDivider(_ line: Int) -> Bool {
            lines[line].isBlank || fences[line] != nil || isHeading(line) || isRule(line)
        }

        /// In code only a blank line does. `Line.isBlank` is never true there.
        private func isFixed(_ line: Int, isPlain: Bool) -> Bool {
            isPlain ? texts[line].allSatisfy(\.isWhitespace) : isDivider(line)
        }

        // MARK: Which lines

        private func touched(_ selection: NSRange) -> ClosedRange<Int> {
            let start = doc.lineIndex(containing: selection.location)
            guard selection.length > 0 else { return start...start }
            return start...max(start, doc.lineIndex(containing: NSMaxRange(selection) - 1))
        }

        /// The block whose code `range` is wholly inside, its marker lines
        /// not counting.
        private func code(around range: ClosedRange<Int>) -> ClosedRange<Int>? {
            guard let fence = fences[range.lowerBound], fence == fences[range.upperBound],
                  fence.lowerBound + 1 <= fence.upperBound - 1
            else { return nil }
            return (fence.lowerBound + 1)...(fence.upperBound - 1)
        }

        /// The item `line` is nested under.
        private func owner(of line: Int) -> Int? {
            var above = line - 1
            while above >= first, !lines[above].isBlank {
                if lines[above].indent < lines[line].indent { return lines[above].isItem ? above : nil }
                above -= 1
            }
            return nil
        }

        /// The last line that belongs with `line`.
        private func end(of line: Int) -> Int {
            fences[line]?.upperBound ?? (lines[line].isItem ? doc.unit(at: line).last : line)
        }

        /// `range`, grown so that no code block and no item is cut in two.
        private func whole(_ range: ClosedRange<Int>) -> ClosedRange<Int> {
            var lower = max(first, fences[range.lowerBound]?.lowerBound ?? range.lowerBound)
            var upper = fences[range.upperBound]?.upperBound ?? range.upperBound
            let shallowest = (lower...upper).filter { !lines[$0].isBlank }.map { lines[$0].indent }.min() ?? 0
            while lines[lower].indent > shallowest, let above = owner(of: lower) { lower = above }
            var top = upper
            while let above = owner(of: top), above >= lower { top = above }
            upper = max(upper, end(of: top))
            return lower...upper
        }

        /// Selected lines, or the whole note when nothing is selected.
        private func scope(_ selection: NSRange, keepingItemsWhole: Bool) -> Scope? {
            let isWholeNote = selection.length == 0
            var range = isWholeNote ? 0...last : touched(selection)
            let first = isWholeNote && !isCode && isHeading(0) ? 1 : self.first
            guard range.upperBound >= first else { return nil }
            range = max(first, range.lowerBound)...range.upperBound
            if isCode { return Scope(lines: range, isPlain: true) }
            if !isWholeNote, let fence = fences[range.lowerBound], fence == fences[range.upperBound] {
                guard let code = code(around: range), code.overlaps(range) else { return nil }
                return Scope(lines: range.clamped(to: code), isPlain: true)
            }
            if keepingItemsWhole { return Scope(lines: whole(range), isPlain: false) }
            let lower = fences[range.lowerBound]?.lowerBound ?? range.lowerBound
            return Scope(lines: lower...(fences[range.upperBound]?.upperBound ?? range.upperBound), isPlain: false)
        }

        private func rows(_ range: Range<Int>) -> [Row] { range.map { Row(text: texts[$0], origin: $0) } }

        // MARK: The tools

        func sort(_ selection: NSRange, descending: Bool) -> Outcome {
            guard let scope = scope(selection, keepingItemsWhole: true) else { return .unavailable }
            var sorted: [Int] = []
            var run: [(key: String, lines: ClosedRange<Int>)] = []
            func finishRun() {
                let order = run.indices.sorted { a, b in
                    switch run[a].key.compare(run[b].key, options: [.caseInsensitive, .numeric, .widthInsensitive], locale: .current) {
                    case .orderedSame: return a < b
                    case .orderedAscending: return !descending
                    case .orderedDescending: return descending
                    }
                }
                for index in order { sorted += run[index].lines }
                run = []
            }
            var line = scope.lines.lowerBound
            while line <= scope.lines.upperBound {
                if isFixed(line, isPlain: scope.isPlain) {
                    finishRun()
                    sorted.append(line)
                    line += 1
                    continue
                }
                let unit = line...(scope.isPlain ? line : min(end(of: line), scope.lines.upperBound))
                if !scope.isPlain, let previous = run.last?.lines.lowerBound,
                   lines[previous].isItem != lines[line].isItem
                    || (lines[line].isItem && lines[previous].indent != lines[line].indent) {
                    finishRun()
                }
                run.append((scope.isPlain ? texts[line] : sortKey(line), unit))
                line = unit.upperBound + 1
            }
            finishRun()
            let result = sorted.map { Row(text: texts[$0], origin: $0) }
            return finish(replacing: scope.lines, with: result, selection, message: "Lines sorted", unchanged: "Already sorted")
        }

        private func body(_ line: Int) -> String {
            let text = texts[line]
            return Checklist.item(in: text)?.body ?? lines[line].ordered?.body ?? Bullet.item(in: text)?.body ?? text
        }

        private func sortKey(_ line: Int) -> String {
            body(line).trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "*=`")))
        }

        func removeDuplicates(_ selection: NSRange) -> Outcome {
            guard let scope = scope(selection, keepingItemsWhole: true) else { return .unavailable }
            var kept: [Row] = []
            // Within one parent: "milk" under two different items is not a duplicate.
            func keep(_ range: ClosedRange<Int>) {
                var seen = Set<String>()
                var line = range.lowerBound
                while line <= range.upperBound {
                    let isFixed = isFixed(line, isPlain: scope.isPlain)
                    let unit = line...(scope.isPlain || isFixed ? line : min(end(of: line), range.upperBound))
                    if isFixed || (!scope.isPlain && body(line).allSatisfy(\.isWhitespace)) || seen.insert(identity(unit, isPlain: scope.isPlain)).inserted {
                        kept.append(Row(text: texts[line], origin: line))
                        if unit.count > 1 { keep((line + 1)...unit.upperBound) }
                    }
                    line = unit.upperBound + 1
                }
            }
            keep(scope.lines)
            let removed = scope.lines.count - kept.count
            return finish(
                replacing: scope.lines, with: kept, selection,
                message: "Removed \(removed) duplicate line\(removed == 1 ? "" : "s")", unchanged: "No duplicate lines"
            )
        }

        /// Equal for lines that say the same. A list number is not part of it;
        /// whether a box is checked is.
        private func identity(_ unit: ClosedRange<Int>, isPlain: Bool) -> String {
            guard !isPlain else { return trimmingEnd(texts[unit.lowerBound]) }
            let line = unit.lowerBound
            let text = texts[line]
            let kind: String
            if let item = Checklist.item(in: text) { kind = item.isChecked ? "[x]" : "[ ]" }
            else if lines[line].ordered != nil { kind = "1." }
            else { kind = lines[line].isItem ? "-" : "" }
            let nested = unit.dropFirst().map { trimmingEnd(texts[$0]) }
            return ([kind + "\n" + body(line).trimmingCharacters(in: .whitespacesAndNewlines)] + nested).joined(separator: "\n")
        }

        func removeBlankLines(_ selection: NSRange) -> Outcome {
            guard let scope = scope(selection, keepingItemsWhole: false) else { return .unavailable }
            let kept = scope.lines.filter { line in
                !texts[line].allSatisfy(\.isWhitespace) || isTerminator(line) || (!scope.isPlain && fences[line] != nil)
            }
            let removed = scope.lines.count - kept.count
            return finish(
                replacing: scope.lines, with: kept.map { Row(text: texts[$0], origin: $0) }, selection,
                message: "Removed \(removed) blank line\(removed == 1 ? "" : "s")", unchanged: "No blank lines"
            )
        }

        func trimSpaces(_ selection: NSRange) -> Outcome {
            guard let scope = scope(selection, keepingItemsWhole: false) else { return .unavailable }
            var changed = 0
            let result = scope.lines.map { line -> Row in
                var row = Row(text: texts[line], origin: line)
                guard scope.isPlain || fences[line] == nil else { return row }
                // An empty item keeps the space it is typed after.
                if !scope.isPlain, lines[line].isItem, body(line).allSatisfy(\.isWhitespace) { return row }
                row.text = trimmingEnd(row.text)
                if !scope.isPlain, !lines[line].isItem, owner(of: line) == nil {
                    let trimmed = String(row.text.drop { $0.isWhitespace })
                    row.trimmed = (row.text as NSString).length - (trimmed as NSString).length
                    row.text = trimmed
                }
                if row.text != texts[line] { changed += 1 }
                return row
            }
            return finish(
                replacing: scope.lines, with: result, selection,
                message: "Trimmed \(changed) line\(changed == 1 ? "" : "s")", unchanged: "No extra spaces"
            )
        }

        private func trimmingEnd(_ text: String) -> String {
            var body = Substring(text)
            while body.last?.isWhitespace == true { body.removeLast() }
            return String(body)
        }

        func join(_ selection: NSRange) -> Outcome {
            var range = touched(selection)
            guard range.upperBound >= first else { return .unavailable }
            range = max(first, range.lowerBound)...range.upperBound
            let code = isCode ? nil : code(around: range).flatMap { $0.contains(range.lowerBound) ? $0 : nil }
            if range.count == 1 {
                guard range.lowerBound < (code?.upperBound ?? last) else { return .unchanged(message: "No line below to join") }
                range = range.lowerBound...(range.lowerBound + 1)
            }
            let isPlain = isCode || code?.contains(range.upperBound) == true
            if !isPlain, range.contains(where: { fences[$0] != nil || !Attachments.references(in: texts[$0]).isEmpty }) {
                return .unavailable
            }
            let full = range.filter { !texts[$0].allSatisfy(\.isWhitespace) }
            guard let head = full.first, range.count > 1, full.count > 1 || !isTerminator(range.upperBound) else {
                return .unchanged(message: "No line below to join")
            }
            let start = trimmingEnd(texts[head])
            let rest = full.dropFirst().map { line in
                (isPlain ? texts[line] : body(line)).trimmingCharacters(in: .whitespacesAndNewlines)
            }.filter { !$0.isEmpty }
            let row = Row(text: ([start] + rest).joined(separator: " "), origin: head)
            let place = lines[range.lowerBound].start
            return finish(
                replacing: range, with: [row], selection, message: nil, unchanged: nil,
                caret: selection.length > 0 ? nil : place + (start as NSString).length
            )
        }

        func duplicate(_ selection: NSRange) -> Outcome {
            var range = touched(selection)
            guard range.upperBound >= first else { return .unavailable }
            range = max(first, range.lowerBound)...range.upperBound
            if !isCode {
                let code = code(around: range)
                let isInside = code.map { $0.contains(range.lowerBound) && $0.contains(range.upperBound) } ?? false
                if !isInside { range = whole(range) }
            }
            let copies = range.map { Row(text: texts[$0], origin: $0, isCopy: true) }
            return finish(rows(0..<(range.upperBound + 1)) + copies + rows((range.upperBound + 1)..<lines.count), selection, .text(inCopy: true))
        }

        func move(_ selection: NSRange, up: Bool) -> Outcome {
            var range = touched(selection)
            guard range.lowerBound >= first else { return .unavailable }
            var bounds = first...last
            var isPlain = isCode
            if !isCode {
                if let code = code(around: range), code.contains(range.lowerBound), code.contains(range.upperBound) {
                    bounds = code
                    isPlain = true
                } else {
                    range = whole(range)
                }
            }
            let block = rows(range.lowerBound..<(range.upperBound + 1))
            if up {
                guard range.lowerBound > bounds.lowerBound else { return .unavailable }
                var above = range.lowerBound - 1
                if !isPlain {
                    let depth = range.filter { !lines[$0].isBlank }.map { lines[$0].indent }.min() ?? 0
                    above = fences[above]?.lowerBound ?? above
                    while let item = owner(of: above), lines[item].indent >= depth { above = item }
                }
                return finish(
                    rows(0..<above) + block + rows(above..<range.lowerBound) + rows((range.upperBound + 1)..<lines.count),
                    selection, .text(inCopy: false)
                )
            }
            guard range.upperBound < bounds.upperBound else { return .unavailable }
            let next = range.upperBound + 1
            let below = isPlain ? next : end(of: next)
            return finish(
                rows(0..<range.lowerBound) + rows(next..<(below + 1)) + block + rows((below + 1)..<lines.count),
                selection, .text(inCopy: false)
            )
        }

        // MARK: Case

        func recase(_ selection: NSRange, _ change: (String) -> String) -> Outcome {
            let target: NSRange
            if selection.length > 0 {
                target = selection
            } else if let word = Emphasis.word(around: selection.location, in: text) {
                target = word
            } else {
                return .unavailable
            }
            var result = ""
            var position = target.location
            for kept in protected(in: target) {
                result += change(text.substring(with: NSRange(location: position, length: kept.location - position)))
                result += text.substring(with: kept)
                position = NSMaxRange(kept)
            }
            result += change(text.substring(with: NSRange(location: position, length: NSMaxRange(target) - position)))
            guard result != text.substring(with: target) else { return .unchanged(message: nil) }
            let length = (result as NSString).length
            return .edited(ListMove.Edit(
                range: target, replacement: result,
                selection: selection.length > 0
                    ? NSRange(location: target.location, length: length)
                    : NSRange(location: min(selection.location, target.location + length), length: 0)
            ), message: nil)
        }

        private static let linkDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        /// Images, link targets, addresses with a scheme, and inline code.
        private static let verbatim = try? NSRegularExpression(
            pattern: "!\\[[^\\]\\n]*\\]\\([^)\\n]*\\)|\\]\\([^)\\n]*\\)|\\b[A-Za-z][A-Za-z0-9+.-]*://\\S+|`[^`\\n]+`"
        )

        /// The parts of `target` where case means something, in order and
        /// not overlapping.
        private func protected(in target: NSRange) -> [NSRange] {
            let touched = touched(target)
            var ranges: [NSRange] = []
            if touched.lowerBound < first { ranges.append(NSRange(location: 0, length: length(0))) }
            let isInCode = isCode || code(around: touched).map { $0.contains(touched.lowerBound) && $0.contains(touched.upperBound) } == true
            if !isInCode {
                for line in touched {
                    let place = NSRange(location: lines[line].start, length: length(line))
                    if fences[line] != nil {
                        ranges.append(place)
                        continue
                    }
                    if let item = Checklist.item(in: texts[line]) {
                        ranges.append(NSRange(location: place.location + item.markerRange.location, length: item.markerRange.length))
                    }
                    for pattern in [Self.verbatim, Self.linkDetector] {
                        ranges += pattern?.matches(in: text as String, range: place).map(\.range) ?? []
                    }
                }
            }
            var result: [NSRange] = []
            for range in ranges.map({ NSIntersectionRange($0, target) }).filter({ $0.length > 0 }).sorted(by: { $0.location < $1.location }) {
                if let last = result.last, range.location <= NSMaxRange(last) {
                    result[result.count - 1] = NSUnionRange(last, range)
                } else {
                    result.append(range)
                }
            }
            return result
        }

        // MARK: Putting it back together

        /// What is selected afterwards.
        private enum After {
            /// The same text as before, or the same place in its copy.
            case text(inCopy: Bool)
            /// This many lines of the result.
            case lines(from: Int, count: Int)
            case caret(Int)
        }

        /// Replaces the lines of `range`, leaving them selected if something was.
        private func finish(
            replacing range: ClosedRange<Int>, with result: [Row], _ selection: NSRange,
            message: String?, unchanged: String?, caret: Int? = nil
        ) -> Outcome {
            let all = rows(0..<range.lowerBound) + result + rows((range.upperBound + 1)..<lines.count)
            let after: After = caret.map { .caret($0) }
                ?? (selection.length > 0 ? .lines(from: range.lowerBound, count: result.count) : .text(inCopy: false))
            return finish(all, selection, after, message: message, unchanged: unchanged)
        }

        private func finish(
            _ all: [Row], _ selection: NSRange, _ after: After, message: String? = nil, unchanged: String? = nil
        ) -> Outcome {
            let all = renumbered(all)
            let new = all.map(\.text).joined(separator: lineBreak)
            guard new != text as String else { return .unchanged(message: unchanged) }

            let breakLength = (lineBreak as NSString).length
            var starts: [Int] = []
            var total = 0
            for row in all {
                starts.append(total)
                total += (row.text as NSString).length + breakLength
            }
            total = (new as NSString).length

            func place(_ location: Int, _ inCopy: Bool) -> Int {
                let line = doc.lineIndex(containing: location)
                guard let index = all.firstIndex(where: { $0.origin == line && $0.isCopy == inCopy }) else {
                    // Its line is gone: the next one that is left.
                    let next = all.indices.filter { all[$0].origin > line && all[$0].isCopy == inCopy }
                        .min { all[$0].origin < all[$1].origin }
                    return next.map { starts[$0] } ?? total
                }
                let row = all[index]
                var column = location - lines[line].start - row.trimmed
                if column >= row.markerEnd, row.markerEnd > 0 { column += row.markerGrowth }
                return starts[index] + min(max(0, column), (row.text as NSString).length)
            }
            let selected: NSRange
            switch after {
            case .caret(let location):
                selected = NSRange(location: min(location, total), length: 0)
            case .text(let inCopy):
                let start = place(selection.location, inCopy)
                let end = selection.length > 0 ? min(place(NSMaxRange(selection) - 1, inCopy) + 1, total) : start
                selected = NSRange(location: start, length: max(0, end - start))
            case .lines(let first, let count):
                let start = first < starts.count ? starts[first] : total
                let end = first + count < starts.count ? starts[first + count] - breakLength : total
                selected = NSRange(location: start, length: count == 0 ? 0 : max(0, end - start))
            }

            let (range, replacement) = Self.difference(from: text, to: new as NSString)
            return .edited(
                ListMove.Edit(range: range, replacement: replacement, selection: selected),
                message: message
            )
        }

        /// Lists that counted in sequence count in sequence again.
        private func renumbered(_ all: [Row]) -> [Row] {
            guard !isCode else { return all }
            var groupOf: [Int: Int] = [:]
            var next: [Int: Int] = [:]
            // A list under an item that was duplicated is a list of its own.
            var nextInCopy: [Int: Int] = [:]
            for line in lines.indices where lines[line].ordered != nil && groupOf[line] == nil {
                guard let group = doc.group(containing: line) else { continue }
                let start = doc.sequentialStart(of: group)
                for unit in group.units { groupOf[unit.head] = line }
                next[line] = start
                nextInCopy[line] = start
            }
            guard !next.isEmpty else { return all }
            let copied = Set(all.filter(\.isCopy).map(\.origin))
            return all.map { row in
                guard let group = groupOf[row.origin], let item = OrderedList.item(in: row.text) else { return row }
                let isOwnList = row.isCopy && owner(of: row.origin).map(copied.contains) == true
                guard let number = isOwnList ? nextInCopy[group] : next[group] else { return row }
                if isOwnList {
                    nextInCopy[group] = OrderedList.number(after: number)
                } else {
                    next[group] = OrderedList.number(after: number)
                }
                guard item.number != number else { return row }
                var row = row
                let marker = "\(number)."
                row.text = (row.text as NSString).replacingCharacters(in: item.markerRange, with: marker)
                row.markerEnd = NSMaxRange(item.markerRange)
                row.markerGrowth = (marker as NSString).length - item.markerRange.length
                return row
            }
        }

        /// The smallest run of whole lines that differs.
        private static func difference(from old: NSString, to new: NSString) -> (NSRange, String) {
            let a = Array((old as String).utf16), b = Array((new as String).utf16)
            let newline = unichar(10)
            var start = 0
            while start < a.count, start < b.count, a[start] == b[start] { start += 1 }
            while start > 0, a[start - 1] != newline { start -= 1 }
            var tail = 0
            while tail < a.count - start, tail < b.count - start, a[a.count - 1 - tail] == b[b.count - 1 - tail] { tail += 1 }
            while tail > 0, a[a.count - tail] != newline { tail -= 1 }
            return (
                NSRange(location: start, length: a.count - tail - start),
                new.substring(with: NSRange(location: start, length: b.count - tail - start))
            )
        }
    }
}
