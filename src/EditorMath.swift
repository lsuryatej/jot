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
        let (results, clockUse) = MathExpression.evaluateNote(MathExpression.lines(of: ns), context: mathClock.context())
        mathCache = (text, results)
        followClock(clockUse)
        return results
    }

    /// `reusingCache` is only for the keystroke path, where the styling pass
    /// a moment earlier evaluated this exact text. Every other caller (rates
    /// arriving, a setting changing) recomputes from scratch, since results
    /// also depend on state outside the text.
    func recomputeMathResults(reusingCache: Bool = false) {
        defer { mathSpeech.resultsUpdated(spokenMathResults) }
        if !reusingCache { mathCache = nil }
        // Lines may have moved, and the number may be a new one.
        copiedMathLine = nil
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

    // MARK: - Answers that go out of date

    /// Keeps `time in Tokyo` and `days until 25 Dec` right while the note
    /// sits open. One timer, set for the moment the answer can next change,
    /// and none at all for a note that never mentions the time.
    private func followClock(_ use: ClockUse) {
        let now = mathClock.context().now
        let next = use.nextChange(after: now)
        guard next != mathClock.next else { return }
        mathClock.next = next
        mathClock.timer?.invalidate()
        mathClock.timer = nil
        guard let next else { return }
        let timer = Timer(timeInterval: max(0.1, next.timeIntervalSince(now)), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.clockMoved() }
        }
        // `.common`, or it waits for a scroll or an open menu to finish.
        RunLoop.main.add(timer, forMode: .common)
        mathClock.timer = timer

        guard !mathClock.isObserving else { return }
        mathClock.isObserving = true
        for name in [Notification.Name.NSSystemTimeZoneDidChange, .NSSystemClockDidChange, .NSCalendarDayChanged,
                     NSLocale.currentLocaleDidChangeNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(clockChanged(_:)), name: name, object: nil)
        }
    }

    /// The day notification arrives on a background thread.
    @objc private nonisolated func clockChanged(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in self?.clockMoved() }
    }

    func clockMoved() {
        guard mathClock.next != nil else { return }
        mathClock.next = nil
        recomputeMathResults()
        needsDisplay = true
    }

    // MARK: - In the margin

    /// One result as it is drawn: what it says and where.
    struct PlacedMathResult {
        let lineRange: NSRange
        /// The result itself, even while "Copied" is drawn in its place.
        let text: String
        let isHint: Bool
        let label: String
        let rect: NSRect
    }

    private func mathAttributes(muted: Bool) -> [NSAttributedString.Key: Any] {
        [
            .font: NSFont.monospacedSystemFont(ofSize: max(10, baseFont.pointSize - 1), weight: .medium),
            // A hint is not an answer, so it does not get the accent the
            // answers use. Muted, it reads as an aside rather than a result.
            .foregroundColor: muted ? ink.secondary : ink.accent,
        ]
    }

    /// The results on screen and their places: see `visibleCharacterRange`.
    ///
    /// Drawing and clicking both ask here. Clicks used to be tested against
    /// what the last draw had recorded, but a draw may cover only part of the
    /// view (a blinking caret), and would forget the rest.
    func placedMathResults() -> [PlacedMathResult] {
        guard let layoutManager, let textContainer, !mathResults.isEmpty else { return [] }
        let visible = visibleCharacterRange()
        let attributes = mathAttributes(muted: false)
        return mathResults.compactMap { lineRange, text, isHint in
            guard NSIntersectionRange(lineRange, visible).length > 0 else { return nil }
            let glyphRange = layoutManager.glyphRange(forCharacterRange: lineRange, actualCharacterRange: nil)
            guard glyphRange.length > 0 else { return nil }
            var lineRect = layoutManager.lineFragmentUsedRect(forGlyphAt: glyphRange.location, effectiveRange: nil)
            lineRect.origin.x += textContainerInset.width
            lineRect.origin.y += textContainerInset.height

            let label = copiedMathLine == lineRange.location ? "Copied" : text
            let size = (label as NSString).size(withAttributes: attributes)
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
            return PlacedMathResult(
                lineRange: lineRange, text: text, isHint: isHint, label: label,
                rect: NSRect(x: x, y: lineRect.minY + (lineRect.height - size.height) / 2, width: size.width, height: size.height)
            )
        }
    }

    func drawMathResults(in dirtyRect: NSRect) {
        for result in placedMathResults() where result.rect.intersects(dirtyRect) {
            let isMuted = result.isHint || copiedMathLine == result.lineRange.location
            (result.label as NSString).draw(in: result.rect, withAttributes: mathAttributes(muted: isMuted))
        }
    }

    /// The result or hint under `point`, with a little room around it: the
    /// text is small.
    func mathResult(at point: NSPoint) -> PlacedMathResult? {
        placedMathResults().first { $0.rect.insetBy(dx: -4, dy: -2).contains(point) }
    }

    // MARK: - Copying

    /// Copies a result exactly as it is shown, and says "Copied" where it was
    /// for a moment. The words change in one step, with nothing moving or
    /// fading, so there is nothing for Reduce Motion to turn off.
    ///
    /// Takes the pasteboard so a test can hand it a private one.
    func copyMathResult(_ text: String, onLineAt lineStart: Int, to pasteboard: NSPasteboard = .general) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        Self.didWritePasteboard?(pasteboard)

        copiedMathLine = lineStart
        needsDisplay = true
        copiedMathReset?.cancel()
        let reset = DispatchWorkItem { [weak self] in
            self?.copiedMathLine = nil
            self?.needsDisplay = true
        }
        copiedMathReset = reset
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.copiedMathDuration, execute: reset)

        if VoiceOver.isRunning { mathSpeech.post("Copied \(text)") }
    }

    static let copiedMathDuration: TimeInterval = 1.2
}

/// What an editor needs to notice that a time-based answer has gone stale.
struct MathClock {
    /// Replaced in tests, which cannot wait for midnight.
    var context: () -> MathContext = { MathContext() }
    /// When the answers can next change, nil for never.
    var next: Date?
    var timer: Timer?
    var isObserving = false
}
