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

    suite("word counts are memoized but never stale") {
        let a = TextStatistics.cached("one two three")
        let b = TextStatistics.cached("one two three four")
        check(a != b, "a different text gives a different answer")
        equal(TextStatistics.cached("one two three"), TextStatistics.of("one two three"), "same as uncached")
    }
}
