import AppKit
import Foundation

/// Inline `**bold**`, `*italic*` and `` `code` `` spans — the three markers
/// that arrive by the hundred when AI chat output gets pasted into a note.
///
/// Same trade as every other marker in this app: the asterisks and backticks
/// stay in the file, so the note is still plain markdown in `cat` and still
/// renders everywhere else, and only the marker characters fold out of the
/// display, leaving the wrapped text styled in their place.
///
/// Underscore emphasis is deliberately absent. `_foo_` and `__foo__` are
/// legal markdown, but these notes are full of `some_var_name`, and an
/// identifier silently turning italic halfway through is a worse outcome
/// than an underscore pair staying literal.
struct Emphasis: Equatable {
    enum Kind: Equatable {
        case strong
        case emphasis
        case code
    }

    /// The wash behind inline code. Monospacing alone is too quiet a signal
    /// at body size, especially when the note's own font is already fixed
    /// pitch and the switch changes nothing at all. Kept neutral and very
    /// translucent so it reads as a tint on whatever paper is underneath
    /// rather than as a second highlighter competing with `Highlight`.
    static let codeBackgroundColor = NSColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 0.16)

    let kind: Kind
    /// The whole span, both markers included.
    let range: NSRange
    /// The two marker spans that fold out of the glyph stream, opening first.
    let markerRanges: [NSRange]
    /// What actually gets styled.
    let contentRange: NSRange

    /// Every emphasis span in `text`, in whole-string coordinates, sorted by
    /// position.
    ///
    /// Computed over the whole note at once, like `Heading.markerRanges` and
    /// `Highlight.matches`, because glyph generation asks about arbitrary
    /// characters without knowing what line they're on.
    /// `math` is the note's `MathExpression.evaluateLines` result when the
    /// caller already has it (the editor does, for its margin); computing it
    /// twice per keystroke was a measurable cost on long notes.
    static func matches(in text: NSString, math: [MathExpression.LineResult?]? = nil) -> [Emphasis] {
        matches(in: text, respectingMath: true, math: math)
    }

    /// `respectingMath: false` is only for checking that a marker pair the
    /// Cmd+B / Cmd+I shortcut is about to write is well formed. Rendering
    /// always respects math.
    private static func matches(in text: NSString, respectingMath: Bool, math precomputed: [MathExpression.LineResult?]? = nil) -> [Emphasis] {
        var results: [Emphasis] = []
        // The same document pass the editor margin uses, so the two agree on
        // which lines are math, totals and functions included.
        let math = respectingMath
            ? (precomputed ?? MathExpression.evaluateLines(MathExpression.lines(of: text)))
            : []
        var lineNumber = 0
        text.enumerateSubstrings(in: NSRange(location: 0, length: text.length), options: [.byLines]) { line, lineRange, _, _ in
            defer { lineNumber += 1 }
            guard let line else { return }
            // On a line with something in the margin, `*` is multiplication:
            // folding `2*3*4` would show `234` next to a result of 24.
            guard !respectingMath || lineNumber >= math.count || math[lineNumber] == nil else { return }
            let lineNS = line as NSString
            // Code first, and the emphasis pass is told to stay out of what it
            // found: inside backticks an asterisk is a character someone meant
            // to type, not a marker.
            let code = codeSpans(in: lineNS)
            var spans = code
            spans.append(contentsOf: emphasisSpans(in: lineNS, avoiding: code.map { $0.range }))
            spans.sort { $0.range.location < $1.range.location }
            results.append(contentsOf: spans.map { $0.offset(by: lineRange.location) })
        }
        return results
    }

    // MARK: - Cmd+B / Cmd+I

    /// One replacement that toggles a marker pair: apply `replacement` over
    /// `range` in a single edit (so it is one undo step), then select
    /// `selection`.
    struct ToggleEdit: Equatable {
        let range: NSRange
        let replacement: String
        let selection: NSRange
    }

    /// What Cmd+B (`.strong`) or Cmd+I (`.emphasis`) does to `text` given the
    /// current `selection`, or nil when it should do nothing.
    ///
    /// A selection works the way it does in a word processor (issue #25):
    /// - If every character of it is already that style, the style comes off
    ///   those characters and only those. A span reaching past the selection
    ///   is split, so the rest of it keeps the style.
    /// - Otherwise the whole selection takes the style, merging with any span
    ///   of that kind it overlaps.
    /// - Bold and italic are independent: italic inside bold nests the
    ///   markers (`**a *b* c**`), and both at once is `***word***`.
    /// - A selection over several lines formats each line on its own, since
    ///   a marker pair cannot cross a line. List and checkbox markers and
    ///   heading hashes stay outside the new markers.
    /// - Whitespace at the ends of each line's part is left outside: the
    ///   parser needs a non-space character just inside each marker.
    /// - Inline code is never styled; a selection reaching over code skips it.
    ///   So does one reaching over a fenced code block, and inside one this
    ///   does nothing.
    ///
    /// With no selection:
    /// - A caret inside a rendered span of the same kind unwraps that span.
    /// - A caret strictly inside a word styles that word, the way Typora and
    ///   VS Code's Markdown All in One behave. Anywhere else an empty pair is
    ///   inserted with the caret between, and pressing again on that empty
    ///   pair takes it back out.
    ///
    /// Every change is checked by parsing the result: it is only committed
    /// when the note reads back as exactly the same text with exactly the
    /// intended styles, and nothing else on those lines different. Anything
    /// the markers cannot express is refused rather than half applied.
    ///
    /// On a math line the asterisks are multiplication and render as such.
    /// Words there can still be styled on request, but a change that would
    /// have to rewrite a `*` the renderer reads as an operator is refused, so
    /// the operators in `2*3*4` are never touched.
    static func toggle(_ kind: Kind, in text: NSString, selection: NSRange) -> ToggleEdit? {
        guard kind != .code else { return nil }
        let marker = kind == .strong ? "**" : "*"
        let markerLength = (marker as NSString).length
        guard selection.location >= 0, NSMaxRange(selection) <= text.length else { return nil }
        let fences = CodeFence.fences(in: text)
        func restyle(_ kind: Kind, in text: NSString, selection: NSRange, caret: Int?) -> ToggleEdit? {
            Self.restyle(kind, in: text, fences: fences, selection: selection, caret: caret)
        }

        if selection.length > 0 {
            return restyle(kind, in: text, selection: selection, caret: nil)
        }

        let caret = selection.location
        guard !fences.contains(where: { $0.touches(caret) }) else { return nil }
        // Unwrap the span the caret sits in.
        let enclosing = matches(in: CodeFence.masked(text, fences: fences)).first { span in
            span.kind == kind && caret > span.range.location && caret < NSMaxRange(span.range)
        }
        if let span = enclosing {
            let content = text.substring(with: span.contentRange)
            let shifted = caret - (span.contentRange.location - span.range.location)
            let place = min(max(span.range.location, shifted), span.range.location + span.contentRange.length)
            // Taking out just this pair can leave the asterisks around it
            // pairing up differently (`a***bc****`), so the line is checked
            // like any other rewrite.
            let lineRange = text.lineRange(for: span.range)
            var contentsEnd = 0
            text.getLineStart(nil, end: nil, contentsEnd: &contentsEnd, for: span.range)
            let lineText = text.substring(with: NSRange(location: lineRange.location, length: contentsEnd - lineRange.location)) as NSString
            let line = StyledLine(lineText)
            var strong = line.strong, emphasis = line.emphasis
            for index in span.contentRange.location..<NSMaxRange(span.contentRange) {
                let local = index - lineRange.location
                guard !line.isMarker[local], !line.isCode[local] else { continue }
                if kind == .strong { strong[local] = false } else { emphasis[local] = false }
            }
            let unwrapped = lineText.replacingCharacters(in: NSRange(location: span.range.location - lineRange.location, length: span.range.length), with: content) as NSString
            if line.reads(as: StyledLine(unwrapped), strong: strong, emphasis: emphasis, loose: nil) {
                return ToggleEdit(range: span.range, replacement: content, selection: NSRange(location: place, length: 0))
            }
            // Otherwise write the whole thing out again, the way a selection
            // of the span's text would, and keep the caret where it was: just
            // before the same visible character, or after the last one.
            // The caret can sit between the closing asterisks, past the content.
            let contentEnd = NSMaxRange(span.contentRange)
            let next = (min(max(caret, span.contentRange.location), contentEnd)..<contentEnd).first {
                !line.isMarker[$0 - lineRange.location]
            }
            if let next {
                return restyle(kind, in: text, selection: span.contentRange, caret: next)
            }
            guard let edit = restyle(kind, in: text, selection: span.contentRange, caret: nil) else { return nil }
            return ToggleEdit(
                range: edit.range,
                replacement: edit.replacement,
                selection: NSRange(location: NSMaxRange(edit.selection), length: 0)
            )
        }

        // An empty pair the caret is sitting in, most likely the one the last
        // press inserted: remove it.
        if starRun(endingAt: caret, in: text) == markerLength,
           starRun(in: text, from: caret) == markerLength {
            return ToggleEdit(
                range: NSRange(location: caret - markerLength, length: markerLength * 2),
                replacement: "",
                selection: NSRange(location: caret - markerLength, length: 0)
            )
        }
        if let word = word(around: caret, in: text) {
            return restyle(kind, in: text, selection: word, caret: caret)
        }
        return ToggleEdit(
            range: selection,
            replacement: marker + marker,
            selection: NSRange(location: caret + markerLength, length: 0)
        )
    }

    /// One line seen as its visible characters, each with the styles it
    /// renders with. Marker characters are not visible; inline code (its
    /// backticks included) is visible but can carry no style.
    private struct StyledLine {
        let text: NSString
        let spans: [Emphasis]
        var isMarker: [Bool]
        var isCode: [Bool]
        var strong: [Bool]
        var emphasis: [Bool]

        init(_ text: NSString) {
            self.text = text
            spans = Emphasis.matches(in: text, respectingMath: false)
            let count = text.length
            isMarker = Array(repeating: false, count: count)
            isCode = Array(repeating: false, count: count)
            strong = Array(repeating: false, count: count)
            emphasis = Array(repeating: false, count: count)
            for span in spans {
                switch span.kind {
                case .code:
                    for index in span.range.location..<NSMaxRange(span.range) { isCode[index] = true }
                case .strong, .emphasis:
                    for marker in span.markerRanges {
                        for index in marker.location..<NSMaxRange(marker) { isMarker[index] = true }
                    }
                    for index in span.contentRange.location..<NSMaxRange(span.contentRange) {
                        if span.kind == .strong { strong[index] = true } else { emphasis[index] = true }
                    }
                }
            }
        }

        var starSpans: [Emphasis] { spans.filter { $0.kind != .code } }

        /// Whether a selected character has a say in turning a style on or
        /// off: visible text that can carry it. A literal asterisk cannot
        /// always (a marker next to it would change the run), so, as in
        /// `reads(as:)`, it is left out.
        func counts(_ index: Int) -> Bool {
            let character = text.character(at: index)
            return !isMarker[index] && !isCode[index] && !Emphasis.isWhitespace(character) && character != Emphasis.star
        }

        func has(_ kind: Kind, at index: Int) -> Bool {
            kind == .strong ? strong[index] : emphasis[index]
        }

        /// What the line looks like on screen: each visible character in
        /// order, with its index in this line and the styles it carries.
        func looks(strong: [Bool]? = nil, emphasis: [Bool]? = nil) -> [(index: Int, character: unichar, style: String)] {
            let strong = strong ?? self.strong
            let emphasis = emphasis ?? self.emphasis
            return (0..<text.length).filter { !isMarker[$0] }.map { index in
                (index, text.character(at: index), (isCode[index] ? "c" : "") + (strong[index] ? "b" : "") + (emphasis[index] ? "i" : ""))
            }
        }

        /// Whether `new` reads as this line with `strong` and `emphasis`
        /// applied: the same visible text, every character styled as
        /// intended. Styling a space changes nothing anyone can see, so
        /// whitespace is compared as text only. So is a literal asterisk
        /// inside `loose` (the user's selection): a marker cannot sit next to
        /// one, so the markers often have to leave it out. Outside the
        /// selection an asterisk must keep its style like anything else.
        func reads(as new: StyledLine, strong: [Bool], emphasis: [Bool], loose: NSRange?) -> Bool {
            let old = looks(strong: strong, emphasis: emphasis)
            let now = new.looks()
            guard old.count == now.count else { return false }
            for (a, b) in zip(old, now) {
                guard a.character == b.character else { return false }
                if Emphasis.isWhitespace(a.character) { continue }
                if a.character == Emphasis.star, let loose, NSLocationInRange(a.index, loose) { continue }
                guard a.style == b.style else { return false }
            }
            return true
        }
    }

    /// The selection path of `toggle`, also used for the word under a caret
    /// (`caret` set, so the caret's place is what gets carried over).
    private static func restyle(_ kind: Kind, in text: NSString, fences: [CodeFence], selection: NSRange, caret: Int?) -> ToggleEdit? {
        struct Work {
            let lineStart: Int
            let line: StyledLine
            /// Line-local, trimmed, after any list marker or heading hashes.
            let target: NSRange
            let isMath: Bool
        }

        let rendered = matches(in: CodeFence.masked(text, fences: fences)).filter { $0.kind != .code }
        var work: [Work] = []
        var lineStart = text.lineRange(for: NSRange(location: selection.location, length: 0)).location
        while true {
            var start = 0, end = 0, contentsEnd = 0
            text.getLineStart(&start, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: lineStart, length: 0))
            let lineText = text.substring(with: NSRange(location: start, length: contentsEnd - start)) as NSString
            let bodyStart = start + bodyOffset(of: lineText as String)
            let low = max(selection.location, bodyStart)
            let high = min(NSMaxRange(selection), contentsEnd)
            if high > low, !fences.contains(where: { $0.touches(start) }) {
                let local = trimmingWhitespace(NSRange(location: low - start, length: high - low), in: lineText)
                if local.length > 0 {
                    let line = StyledLine(lineText)
                    // A line the renderer treats as math shows none of its
                    // asterisks as markers.
                    let shown = rendered
                        .filter { $0.range.location >= start && NSMaxRange($0.range) <= contentsEnd }
                        .map { $0.offset(by: -start) }
                    work.append(Work(lineStart: start, line: line, target: local, isMath: shown != line.starSpans))
                }
            }
            if end >= NSMaxRange(selection) || end >= text.length || end == start { break }
            lineStart = end
        }

        // On or off, decided once over the whole selection the way a word
        // processor does: off only when every character already has it.
        var meaningful = 0
        var allHave = true
        for item in work {
            for index in item.target.location..<NSMaxRange(item.target) {
                let line = item.line
                guard line.counts(index) else { continue }
                meaningful += 1
                if !line.has(kind, at: index) { allHave = false }
            }
        }
        guard meaningful > 0 else { return nil }
        let turnOn = !allHave

        struct Rewrite {
            let range: NSRange      // whole-string, old text
            let replacement: String
            let newOffset: [Int: Int]   // line-local visible index -> offset in replacement
            let item: Work
        }
        var rewrites: [Rewrite] = []
        for item in work {
            let line = item.line
            let hasMeaningful = (item.target.location..<NSMaxRange(item.target)).contains { line.counts($0) }
            guard hasMeaningful else { continue }

            // Rewrite every span the selection touches, whole, and every span
            // those touch: a span split or merged has to be written out again.
            var region = item.target
            var grew = true
            while grew {
                grew = false
                for span in line.starSpans where NSIntersectionRange(span.range, region).length > 0 {
                    let union = NSUnionRange(span.range, region)
                    if union != region { region = union; grew = true }
                }
            }
            if item.isMath, line.starSpans.contains(where: { NSIntersectionRange($0.range, region).length > 0 }) {
                return nil
            }

            var strong = line.strong
            var emphasis = line.emphasis
            for index in item.target.location..<NSMaxRange(item.target) where !line.isMarker[index] && !line.isCode[index] {
                if kind == .strong { strong[index] = turnOn } else { emphasis[index] = turnOn }
            }

            // Where bold and italic cross there is more than one way to write
            // the markers, and mid-word some of them run together into an
            // asterisk run that pairs differently. The first that parses back
            // right wins, simplest first.
            let attempts = [0, 1, 2, 3].lazy.compactMap { layout -> (text: String, offsets: [Int: Int])? in
                guard let written = write(region, of: line, strong: strong, emphasis: emphasis, layout: layout) else { return nil }
                let newLine = line.text.replacingCharacters(in: region, with: written.text) as NSString
                return line.reads(as: StyledLine(newLine), strong: strong, emphasis: emphasis, loose: item.target) ? written : nil
            }
            guard let written = attempts.first else { return nil }

            rewrites.append(Rewrite(
                range: NSRange(location: item.lineStart + region.location, length: region.length),
                replacement: written.text,
                newOffset: written.offsets,
                item: item
            ))
        }
        guard let first = rewrites.first, let last = rewrites.last else { return nil }

        // One edit from the first rewritten span to the last, so the change is
        // a single undo step however many lines it covers.
        var replacement = ""
        var delta = 0
        var newStarts: [Int] = []
        for (index, rewrite) in rewrites.enumerated() {
            if index > 0 {
                let previousEnd = NSMaxRange(rewrites[index - 1].range)
                replacement += text.substring(with: NSRange(location: previousEnd, length: rewrite.range.location - previousEnd))
            }
            newStarts.append(rewrite.range.location + delta)
            replacement += rewrite.replacement
            delta += (rewrite.replacement as NSString).length - rewrite.range.length
        }

        /// Where a visible character of a rewritten line ends up.
        func newPosition(_ rewriteIndex: Int, _ localIndex: Int) -> Int? {
            let rewrite = rewrites[rewriteIndex]
            let regionStart = rewrite.range.location - rewrite.item.lineStart
            return rewrite.newOffset[localIndex - regionStart].map { newStarts[rewriteIndex] + $0 }
        }
        /// The characters the new selection should run between: visible and
        /// not whitespace, so it neither starts nor ends on a marker.
        func visible(_ item: Work) -> [Int] {
            (item.target.location..<NSMaxRange(item.target)).filter {
                !item.line.isMarker[$0] && !isWhitespace(item.line.text.character(at: $0))
            }
        }

        let newSelection: NSRange
        if let caret {
            guard let place = newPosition(0, caret - first.item.lineStart) else { return nil }
            newSelection = NSRange(location: place, length: 0)
        } else {
            guard let firstVisible = visible(first.item).first,
                  let lastVisible = visible(last.item).last,
                  let start = newPosition(0, firstVisible),
                  let end = newPosition(rewrites.count - 1, lastVisible)
            else { return nil }
            newSelection = NSRange(location: start, length: end + 1 - start)
        }

        return ToggleEdit(
            range: NSRange(location: first.range.location, length: NSMaxRange(last.range) - first.range.location),
            replacement: replacement,
            selection: newSelection
        )
    }

    /// Writes `region` of `line` out again with markers for `strong` and
    /// `emphasis`, returning the new text and, for each visible character
    /// (by its index relative to `region`), where it lands in that text.
    private static func write(_ region: NSRange, of line: StyledLine, strong: [Bool], emphasis: [Bool], layout: Int = 0) -> (text: String, offsets: [Int: Int])? {
        let cutLonger = layout & 1 != 0
        let repeatOverlap = layout & 2 != 0
        let characters = (region.location..<NSMaxRange(region)).filter { !line.isMarker[$0] }

        struct Run { var kind: Kind; var low: Int; var high: Int }   // positions in `characters`
        // A marker needs a non-space just inside it, and a literal asterisk
        // there would run into the marker and change how many it has.
        func isEdge(_ position: Int) -> Bool {
            let character = line.text.character(at: characters[position])
            return isWhitespace(character) || character == star
        }
        func trimmed(_ run: Run) -> Run? {
            var run = run
            while run.low < run.high, isEdge(run.low) { run.low += 1 }
            while run.high > run.low, isEdge(run.high - 1) { run.high -= 1 }
            return run.low < run.high ? run : nil
        }

        var runs: [Run] = []
        for kind in [Kind.strong, .emphasis] {
            let flags = kind == .strong ? strong : emphasis
            var open: Int?
            for position in 0...characters.count {
                let on = position < characters.count && flags[characters[position]] && !line.isCode[characters[position]]
                if on, open == nil { open = position }
                if !on, let low = open {
                    if let run = trimmed(Run(kind: kind, low: low, high: position)) { runs.append(run) }
                    open = nil
                }
            }
        }

        // Markers must nest. Where a bold run and an italic run cross, the
        // shorter (or with `cutLonger`, the longer) is cut at the other's
        // edge so each piece sits wholly inside or wholly outside it. With
        // `repeatOverlap` the run left whole is also repeated over the
        // overlap. That changes no style, but it changes how many asterisks
        // sit together, which is sometimes what lets them pair:
        // `**a******bc***d*` where `**a*bc****d*` reads wrong.
        var repeats: [Run] = []
        var crossing = true
        while crossing {
            crossing = false
            search: for a in runs.indices {
                for b in runs.indices where a != b {
                    let x = runs[a], y = runs[b]
                    guard x.low < y.low, y.low < x.high, x.high < y.high else { continue }
                    let cut: [Run?]
                    if (x.high - x.low < y.high - y.low) != cutLonger {
                        cut = [trimmed(Run(kind: x.kind, low: x.low, high: y.low)), trimmed(Run(kind: x.kind, low: y.low, high: x.high))]
                        if repeatOverlap, let overlap = trimmed(Run(kind: y.kind, low: y.low, high: x.high)) { repeats.append(overlap) }
                        runs.remove(at: a)
                    } else {
                        cut = [trimmed(Run(kind: y.kind, low: y.low, high: x.high)), trimmed(Run(kind: y.kind, low: x.high, high: y.high))]
                        if repeatOverlap, let overlap = trimmed(Run(kind: x.kind, low: y.low, high: x.high)) { repeats.append(overlap) }
                        runs.remove(at: b)
                    }
                    runs.append(contentsOf: cut.compactMap { $0 })
                    crossing = true
                    break search
                }
            }
        }
        // Added only now, so they never feed the loop above. One that ends
        // up crossing something is caught by the check on the result.
        runs += repeats

        func marker(_ kind: Kind) -> [unichar] { kind == .strong ? [star, star] : [star] }
        var output: [unichar] = []
        var offsets: [Int: Int] = [:]
        for position in 0...characters.count {
            // Close innermost first, then open outermost first. With bold and
            // italic over exactly the same text, italic is the outer pair.
            let closing = runs.filter { $0.high == position }
                .sorted { ($0.low, $0.kind == .strong ? 1 : 0) > ($1.low, $1.kind == .strong ? 1 : 0) }
            for run in closing { output += marker(run.kind) }
            let opening = runs.filter { $0.low == position }
                .sorted { ($0.high, $0.kind == .strong ? 0 : 1) > ($1.high, $1.kind == .strong ? 0 : 1) }
            for run in opening { output += marker(run.kind) }
            guard position < characters.count else { break }
            offsets[characters[position] - region.location] = output.count
            output.append(line.text.character(at: characters[position]))
        }
        return (String(utf16CodeUnits: output, count: output.count), offsets)
    }

    /// Where the text of a line starts, past any list or checkbox marker or
    /// heading hashes, so a style applied to the whole line leaves those
    /// outside its markers and the line stays a list item or a heading.
    private static func bodyOffset(of line: String) -> Int {
        let length = (line as NSString).length
        if let heading = Heading.parse(line) { return heading.markerLength }
        if let item = Checklist.item(in: line) { return length - (item.body as NSString).length }
        if let item = Bullet.item(in: line) { return length - (item.body as NSString).length }
        if let item = OrderedList.item(in: line) { return length - (item.body as NSString).length }
        return 0
    }

    private static func trimmingWhitespace(_ range: NSRange, in text: NSString) -> NSRange {
        var start = range.location
        var end = NSMaxRange(range)
        while start < end, isWhitespace(text.character(at: start)) { start += 1 }
        while end > start, isWhitespace(text.character(at: end - 1)) { end -= 1 }
        return NSRange(location: start, length: end - start)
    }

    private static func isWhitespace(_ character: unichar) -> Bool {
        guard let scalar = Unicode.Scalar(character) else { return false }
        return CharacterSet.whitespacesAndNewlines.contains(scalar)
    }

    private static func isWordCharacter(_ character: unichar) -> Bool {
        guard let scalar = Unicode.Scalar(character) else { return false }
        return CharacterSet.alphanumerics.contains(scalar)
    }

    /// The word the caret is strictly inside, or nil when the caret is at a
    /// word's edge or not touching one.
    private static func word(around caret: Int, in text: NSString) -> NSRange? {
        guard caret > 0, caret < text.length,
              isWordCharacter(text.character(at: caret - 1)),
              isWordCharacter(text.character(at: caret))
        else { return nil }
        var start = caret
        while start > 0, isWordCharacter(text.character(at: start - 1)) { start -= 1 }
        var end = caret
        while end < text.length, isWordCharacter(text.character(at: end)) { end += 1 }
        return NSRange(location: start, length: end - start)
    }

    private static func starRun(endingAt end: Int, in text: NSString) -> Int {
        var index = end
        while index > 0, text.character(at: index - 1) == star { index -= 1 }
        return end - index
    }

    // MARK: - Scanning

    private static let star: unichar = 42
    private static let backtick: unichar = 96

    /// Backtick pairs, matched left to right and shortest-first. A lone
    /// backtick with no partner, and an empty `` `` `` pair, both stay
    /// literal — nothing folds unless there is something between the marks
    /// worth folding for.
    private static func codeSpans(in line: NSString) -> [Emphasis] {
        var spans: [Emphasis] = []
        var index = 0
        while index < line.length {
            guard line.character(at: index) == backtick else {
                index += 1
                continue
            }
            var end = index + 1
            while end < line.length, line.character(at: end) != backtick { end += 1 }
            guard end < line.length, end > index + 1 else {
                index += 1
                continue
            }
            spans.append(Emphasis(
                kind: .code,
                range: NSRange(location: index, length: end - index + 1),
                markerRanges: [NSRange(location: index, length: 1), NSRange(location: end, length: 1)],
                contentRange: NSRange(location: index + 1, length: end - index - 1)
            ))
            index = end + 1
        }
        return spans
    }

    /// Asterisk spans, read the way CommonMark reads them, so bold and italic
    /// can nest: `**a *b* c**`, `*a **b** c*`, and `***both***`.
    ///
    /// Code spans are walls: an asterisk pair never reaches across one, so
    /// each stretch of the line between them is read on its own.
    private static func emphasisSpans(in line: NSString, avoiding code: [NSRange]) -> [Emphasis] {
        var spans: [Emphasis] = []
        var start = 0
        for wall in code + [NSRange(location: line.length, length: 0)] {
            if wall.location > start {
                spans.append(contentsOf: delimitedSpans(in: line, from: start, to: wall.location))
            }
            start = NSMaxRange(wall)
        }
        return spans
    }

    /// A run of asterisks and how much of it has been used up: closing
    /// markers are taken from its left, opening ones from its right, so a
    /// marker is always the part nearest the text it wraps.
    private struct Delimiter {
        let position: Int
        let length: Int
        let canOpen: Bool
        let canClose: Bool
        var usedLeft = 0
        var usedRight = 0
        var remaining: Int { length - usedLeft - usedRight }
    }

    /// CommonMark's delimiter-run matching, with one simplification: a run
    /// can open when the character after it is not a space, and close when
    /// the character before it is not a space. That keeps `* a bullet` and
    /// `a * b * c` literal, and `snake*case*` italic as it always was here.
    private static func delimitedSpans(in line: NSString, from start: Int, to end: Int) -> [Emphasis] {
        var delimiters: [Delimiter] = []
        var index = start
        while index < end {
            guard line.character(at: index) == star else {
                index += 1
                continue
            }
            let length = min(starRun(in: line, from: index), end - index)
            let after = index + length
            let canOpen = after < line.length && !isWhitespace(line.character(at: after))
            let canClose = index > 0 && !isWhitespace(line.character(at: index - 1))
            delimiters.append(Delimiter(position: index, length: length, canOpen: canOpen, canClose: canClose))
            index = after
        }

        var spans: [Emphasis] = []
        var openers: [Int] = []
        // Whether an opener can pair with a closer depends on the closer only
        // through its length mod 3 and whether it can open too. After a
        // search for one of those six kinds of closer comes up empty, the
        // openers it looked at are known not to pair with that kind, so the
        // next search for it stops above them (CommonMark's openers_bottom).
        // Without this a long line of unpaired openers is scanned again for
        // every closer.
        var bottom = Array(repeating: 0, count: 6)
        func removeOpener(at slot: Int) {
            openers.remove(at: slot)
            for kind in bottom.indices where bottom[kind] > slot { bottom[kind] -= 1 }
        }
        for closer in delimiters.indices {
            if delimiters[closer].canClose {
                let kind = (delimiters[closer].length % 3) * 2 + (delimiters[closer].canOpen ? 1 : 0)
                while delimiters[closer].remaining > 0 {
                    // The nearest opener that can pair with this closer. The
                    // "rule of 3" is what makes `***a***` and `*a**b*` read
                    // the way every other markdown renderer reads them.
                    var found: Int?
                    for slot in (min(bottom[kind], openers.count)..<openers.count).reversed() {
                        let opener = delimiters[openers[slot]]
                        let either = opener.canClose || delimiters[closer].canOpen
                        let sum = opener.length + delimiters[closer].length
                        if either, sum % 3 == 0, !(opener.length % 3 == 0 && delimiters[closer].length % 3 == 0) { continue }
                        found = slot
                        break
                    }
                    guard let slot = found else {
                        bottom[kind] = openers.count
                        break
                    }
                    let opener = openers[slot]
                    let use = delimiters[opener].remaining >= 2 && delimiters[closer].remaining >= 2 ? 2 : 1
                    let open = NSRange(
                        location: delimiters[opener].position + delimiters[opener].length - delimiters[opener].usedRight - use,
                        length: use
                    )
                    let close = NSRange(location: delimiters[closer].position + delimiters[closer].usedLeft, length: use)
                    delimiters[opener].usedRight += use
                    delimiters[closer].usedLeft += use
                    spans.append(Emphasis(
                        kind: use == 2 ? .strong : .emphasis,
                        range: NSRange(location: open.location, length: NSMaxRange(close) - open.location),
                        markerRanges: [open, close],
                        contentRange: NSRange(location: NSMaxRange(open), length: close.location - NSMaxRange(open))
                    ))
                    // Anything still open between the two can no longer pair
                    // with anything: it would cross this span.
                    openers.removeSubrange((slot + 1)...)
                    for kind in bottom.indices { bottom[kind] = min(bottom[kind], openers.count) }
                    if delimiters[opener].remaining == 0 { removeOpener(at: slot) }
                }
            }
            if delimiters[closer].canOpen, delimiters[closer].remaining > 0 {
                openers.append(closer)
            }
        }
        // Outer spans first where two start together, so a caller walking
        // them in order meets the enclosing one first.
        return spans.sorted { ($0.range.location, -$0.range.length) < ($1.range.location, -$1.range.length) }
    }

    private static func starRun(in line: NSString, from start: Int) -> Int {
        var index = start
        while index < line.length, line.character(at: index) == star { index += 1 }
        return index - start
    }

    private func offset(by delta: Int) -> Emphasis {
        Emphasis(
            kind: kind,
            range: NSRange(location: range.location + delta, length: range.length),
            markerRanges: markerRanges.map { NSRange(location: $0.location + delta, length: $0.length) },
            contentRange: NSRange(location: contentRange.location + delta, length: contentRange.length)
        )
    }
}
