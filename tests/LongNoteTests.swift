import AppKit

// Guards for the long-note performance work: each shortcut taken on the
// keystroke path must give exactly the answer the slow, whole-note version
// gave. Timing itself is measured outside the suite (see
// antinote-research/jot-comparison/performance.md); these check correctness.

private func lineByLineMatches(_ text: String) -> [LinkMatch] {
    let ns = text as NSString
    var all: [LinkMatch] = []
    ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: [.byLines, .substringNotRequired]) { _, _, enclosing, _ in
        all += LinkShrink.matches(in: text, range: enclosing)
    }
    return all
}

func runLongNoteTests() {

    suite("incremental link scan matches a full rescan after every kind of edit") {
        var rng = SystemRandomNumberGenerator()
        let pieces = ["plain words here", "https://example.com/a/long/path/to/something?x=1",
                      "see www.apple.com/macos/whats-new-in-this-release for more", "",
                      "two links https://github.com/lsuryatej/jot/issues/9 and https://example.org/a/b/c/d/e"]
        var text = (0..<40).map { _ in pieces.randomElement(using: &rng)! }.joined(separator: "\n")
        var matches = lineByLineMatches(text)
        let inserts = ["x", "\n", "https://example.net/a/b/c/d/e/f", " ", "abc\ndef", ""]
        var mismatches = 0
        for _ in 0..<300 {
            let ns = text as NSString
            let location = Int.random(in: 0...ns.length, using: &rng)
            let removeLength = Int.random(in: 0...min(12, ns.length - location), using: &rng)
            let insert = inserts.randomElement(using: &rng)!
            let new = ns.replacingCharacters(in: NSRange(location: location, length: removeLength), with: insert)
            let delta = (insert as NSString).length - removeLength
            let edited = NSRange(location: location, length: (insert as NSString).length)
            matches = LinkShrink.updating(matches, in: new, editedRange: edited, delta: delta)
            text = new
            // Compared with a full rescan done line by line: NSDataDetector run
            // over a whole long, garbled note sometimes returns nothing at all
            // where scanning its lines finds the links, so "the whole note in
            // one call" is not a stable reference.
            let full = lineByLineMatches(text)
            if matches != full { mismatches += 1; matches = full }
        }
        equal(mismatches, 0, "300 random edits, incremental always equals full")
    }

    suite("an edit spanning two garbled lines finds the link in the second") {
        // Found by the random test above, about once in 30,000 edits.
        let first = "https://example.cohttps:example.net/a/b/c/"
        let second = "/e/f/a/long/path/to/sohttps://exnet/a/b/c/d/e/fmething?x=1"
        let text = first + "\n" + second + "\n"
        let edit = NSRange(location: (first as NSString).length, length: 1)
        equal(LinkShrink.updating([], in: text, editedRange: edit, delta: 1), lineByLineMatches(text), "same as line by line")
        check(!lineByLineMatches(text).isEmpty, "and there is a link to find")
        equal(LinkShrink.matches(in: text), lineByLineMatches(text), "and opening the note finds the same links")
    }

    suite("list and code mode read only the first line, with the old answers") {
        let long = "code\n" + String(repeating: "line of text\n", count: 5000)
        check(CodeBlock.isCodeMode(long, keyword: "code"), "code keyword first line")
        check(!CodeBlock.isCodeMode("  code it\nx", keyword: "code"), "keyword plus words is not code")
        check(CodeBlock.isCodeMode("  Code  ", keyword: "code"), "single line, padded, any case")
        check(!CodeBlock.isCodeMode("", keyword: "code"), "empty note")
        check(Checklist.isListMode("list\n- [ ] a", keyword: "list"), "list keyword first line")
        check(!Checklist.isListMode("listen to the podcast\nlist", keyword: "list"), "only the first line counts")
        check(!Checklist.isListMode("\nlist", keyword: "list"), "a blank first line is not the keyword")
    }

    suite("the shared math pass gives the same margin as evaluating from scratch") {
        let view = makeTextView("a = 2\nb = a * 3\n\n10\n20\ntotal\nsqrt(16)")
        view.recomputeMathResults()
        let ns = view.string as NSString
        let fresh = MathExpression.evaluateLines(MathExpression.lines(of: ns)).compactMap { $0?.text }
        equal(view.mathResultTextsForTesting, fresh, "margin equals a fresh evaluation")
        view.setSelectedRange(NSRange(location: 4, length: 1))
        view.insertText("5", replacementRange: view.selectedRange())
        let afterEdit = MathExpression.evaluateLines(MathExpression.lines(of: view.string as NSString)).compactMap { $0?.text }
        equal(view.mathResultTextsForTesting, afterEdit, "and still does after an edit through the keystroke path")
        check(view.mathResultTextsForTesting.contains("15"), "b followed a's new value")
    }
}

func runRestyleRangeTests() {
    suite("restyle range: only the edited lines, unless a later line's math status flips") {
        let text = "a = 2\nx\nb = a * 3\nprose\n2*3*4" as NSString
        let flags = [true, false, true, false, true]
        let edit = NSRange(location: 6, length: 1)   // the "x" line
        let r = ChecklistTextView.restyleRange(in: text, editedRange: edit, oldMathLines: flags, newMathLines: flags, includeFirstLine: false)
        equal(r, text.lineRange(for: edit), "nothing else changed status: just the edited line")

        var flipped = flags; flipped[4] = false
        let r2 = ChecklistTextView.restyleRange(in: text, editedRange: edit, oldMathLines: flags, newMathLines: flipped, includeFirstLine: false)
        check(NSMaxRange(r2) == text.length, "a later line that stopped being math is restyled too")
        check(r2.location == text.lineRange(for: edit).location, "and nothing above the edit")

        let r3 = ChecklistTextView.restyleRange(in: text, editedRange: edit, oldMathLines: flags, newMathLines: flags, includeFirstLine: true)
        equal(r3.location, 0, "a title-styled first line is included")

        let r4 = ChecklistTextView.restyleRange(in: text, editedRange: edit, oldMathLines: [], newMathLines: flags, includeFirstLine: false)
        equal(r4, text.lineRange(for: edit), "no previous state: just the edited lines")

        let r5 = ChecklistTextView.restyleRange(in: text, editedRange: NSRange(location: 7, length: 1), oldMathLines: flags, newMathLines: flags, includeFirstLine: false)
        equal(r5, NSRange(location: 6, length: 12), "a typed line break also restyles the line it made")
    }

    suite("Return in the middle of a heading leaves ordinary text below it") {
        let view = makeTextView("a\n# big words")
        view.setSelectedRange(NSRange(location: 8, length: 0))
        view.insertNewline(nil)
        let font = view.textStorage?.attribute(.font, at: 10, effectiveRange: nil) as? NSFont
        equal(font?.pointSize, 13, "the half that moved down is body size")
    }

    suite("typing a variable definition restyles the later line that changes from emphasis to math") {
        let view = makeTextView("x\n2*3*4")
        view.recomputeMathResults()
        // "2*3*4" is math from the start (a product), so check a case whose
        // status really flips: "a*b*c" is emphasis until a, b, c are defined.
        let flipView = makeTextView("\nn*n*n")
        flipView.recomputeMathResults()
        let before = flipView.textStorage?.attribute(.font, at: 3, effectiveRange: nil) as? NSFont
        check(before.map { $0.fontDescriptor.symbolicTraits.contains(.italic) } ?? false, "before: n*n*n reads as emphasis (the middle n is italic)")
        flipView.setSelectedRange(NSRange(location: 0, length: 0))
        flipView.insertText("n = 2", replacementRange: flipView.selectedRange())
        flipView.recomputeMathResults()
        check(flipView.mathResultTextsForTesting.contains("8"), "n*n*n now evaluates to 8")
        let ns = flipView.string as NSString
        let last = ns.lineRange(for: NSRange(location: ns.length - 1, length: 0))
        let font = flipView.textStorage?.attribute(.font, at: last.location + 2, effectiveRange: nil) as? NSFont
        check(font.map { !$0.fontDescriptor.symbolicTraits.contains(.italic) } ?? false, "the later line lost its emphasis styling without being edited")
    }
}
