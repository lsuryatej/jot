import AppKit

/// Math results in the margin.
extension ChecklistTextView {
    /// Where an inline math result sits horizontally: just past the end of
    /// its line, but never further right than the container's edge. Bounded
    /// both ways so short and long lines land in the same visible margin.
    static func mathResultX(textEnd: CGFloat, resultWidth: CGFloat, containerRight: CGFloat) -> CGFloat {
        min(max(textEnd + 16, containerRight - resultWidth - 14), containerRight - resultWidth - 4)
    }

    // MARK: - Inline math

    /// The drawn results in the form accessibility reads them.
    var spokenMathResults: [SpokenMathResult] {
        mathResults.map { SpokenMathResult(lineRange: $0.lineRange, text: $0.text, isHint: $0.isHint) }
    }

    /// The margin's text, top to bottom, for tests.
    var mathResultTextsForTesting: [String] { mathResults.map(\.text) }

    /// Always handed `parsedText`, so sums in fenced code are not math.
    func documentMath(_ ns: NSString) -> [MathExpression.LineResult?] {
        let text = ns as String
        if let mathCache, mathCache.text == text { return mathCache.results }
        let results = MathExpression.evaluateLines(MathExpression.lines(of: ns))
        mathCache = (text, results)
        return results
    }

    /// `reusingCache` is only for the keystroke path, where the styling pass
    /// a moment earlier evaluated this exact text. Every other caller (rates
    /// arriving, a setting changing) recomputes from scratch, since results
    /// also depend on state outside the text.
    func recomputeMathResults(reusingCache: Bool = false) {
        defer { mathSpeech.resultsUpdated(spokenMathResults) }
        if !reusingCache { mathCache = nil }
        // Math results are a parse of the text, so they stay out of a code
        // block like every other parser.
        guard !isCodeMode else { mathResults = []; return }
        let ns = parsedText
        var ranges: [NSRange] = []
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: [.byLines, .substringNotRequired]) { _, lineRange, _, _ in
            ranges.append(lineRange)
        }
        // One shared document pass (variables, totals, functions), so this
        // and `Emphasis.showsMathResult` can never disagree about which
        // lines are math.
        var results: [(NSRange, String, Bool)] = []
        let math = documentMath(ns)
        lastMathLines = math.map { $0 != nil }
        for (range, result) in zip(ranges, math) {
            guard let result else { continue }
            results.append((range, result.text, result.isHint))
        }
        mathResults = results
    }

    func drawMathResults(in dirtyRect: NSRect) {
        mathHintRects = []
        guard let layoutManager, let textContainer, !mathResults.isEmpty else { return }
        let font = NSFont.monospacedSystemFont(ofSize: max(10, baseFont.pointSize - 1), weight: .medium)
        let resultAttributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: ink.accent,
        ]
        // A hint is not an answer, so it does not get the accent the answers
        // use. Muted, it reads as an aside rather than as a result.
        let hintAttributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: ink.secondary,
        ]

        // Results on screen only: see `visibleCharacterRange`. The visible
        // rect, not `dirtyRect`, because `mathHintRects` is also what clicks
        // are hit-tested against and must cover every hint the user can see.
        let visible = visibleCharacterRange()
        for (lineRange, text, isHint) in mathResults {
            guard NSIntersectionRange(lineRange, visible).length > 0 else { continue }
            let attributes = isHint ? hintAttributes : resultAttributes
            let glyphRange = layoutManager.glyphRange(forCharacterRange: lineRange, actualCharacterRange: nil)
            guard glyphRange.length > 0 else { continue }
            let fragment = layoutManager.lineFragmentUsedRect(
                forGlyphAt: glyphRange.location,
                effectiveRange: nil
            )
            var lineRect = fragment
            lineRect.origin.x += textContainerInset.width
            lineRect.origin.y += textContainerInset.height
            guard lineRect.intersects(dirtyRect) else { continue }

            let size = (text as NSString).size(withAttributes: attributes)
            // Right-aligned in the margin, never overlapping the text itself
            // even on a long line — it simply sits past the end of it.
            //
            // Bounded against the text container's own width, not the view's
            // `bounds.width`: the scroll view can report a wider bounds than
            // what is actually visible, which pushed results out past the
            // window edge where they were clipped.
            let textEnd = lineRect.minX + layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer).width
            let rightEdge = textContainer.size.width + textContainerInset.width
            let x = Self.mathResultX(textEnd: textEnd, resultWidth: size.width, containerRight: rightEdge)
            let drawRect = NSRect(x: x, y: lineRect.minY + (lineRect.height - size.height) / 2, width: size.width, height: size.height)
            (text as NSString).draw(in: drawRect, withAttributes: attributes)
            if isHint { mathHintRects.append(drawRect) }
        }
    }
}
