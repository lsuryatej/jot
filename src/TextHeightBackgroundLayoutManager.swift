import AppKit

/// Draws `.backgroundColor` runs at the height of the text itself rather than
/// the height of the line fragment holding it.
///
/// Exactly the correction `caretRect` already makes, for exactly the same
/// reason. A line-height multiple adds its extra leading above the glyphs, and
/// AppKit fills the whole fragment, so a highlight ends up painted across the
/// gap above its own words and into the descenders of the line before it. The
/// effect had always been there on `==highlights==`; inline code made it
/// impossible to ignore, because pasted output is full of code spans.
final class TextHeightBackgroundLayoutManager: NSLayoutManager {
    /// Moves one incoming background rect onto the baseline of the line
    /// fragment it belongs to, at the height of its own font. Returns nil when
    /// this fragment is not the rect's fragment.
    ///
    /// Pure on purpose, exactly like `caretRect`: the two mistakes below are
    /// invisible from the drawing code and impossible to catch through an
    /// AppKit override, so the math lives somewhere a test can reach it
    /// without a layout manager, a text storage, or a window server.
    ///
    /// - Parameters:
    ///   - rect: the rect AppKit wants filled, in the text view's coordinates.
    ///   - lineFragment: the fragment, in the text container's coordinates.
    ///   - baselineOffset: the glyph baseline's y within that fragment.
    ///   - containerInset: the text view's `textContainerInset`.
    ///   - font: the font of the run being washed, not the line's first font.
    static func backgroundRect(
        for rect: NSRect,
        lineFragment: NSRect,
        baselineOffset: CGFloat,
        containerInset: NSSize,
        font: NSFont
    ) -> NSRect? {
        // Trap one: the rect arrives with the container inset already applied
        // while fragments are measured from the container's own origin. At
        // this app's 38pt top inset the two spaces never overlap at all, so an
        // intersection test against a raw fragment silently matches nothing
        // and every rect falls through uncorrected.
        let fragment = lineFragment.offsetBy(dx: containerInset.width, dy: containerInset.height)
        guard fragment.intersects(rect) else { return nil }

        // Trap two: a line-height multiple does not inflate this rect. It
        // pushes the glyphs down inside a taller fragment and leaves the rect
        // behind at the top, so the box is already the right height and simply
        // in the wrong place. Guarding on height and bailing out therefore
        // corrects nothing. Always reposition.
        var corrected = rect
        corrected.origin.y = fragment.minY + baselineOffset - ceil(font.ascender)
        corrected.size.height = ceil(font.ascender - font.descender)
        return corrected
    }

    /// Which of `lineFragments` one incoming wash rect belongs to: the one it
    /// overlaps most, vertically. Nil when it overlaps none.
    ///
    /// Issue #24. AppKit rounds each rect out to whole points before handing
    /// it over, so with a line-height multiple above 1.0, where fragment
    /// edges are fractional, the rect for a wrapped highlight's second line
    /// pokes a fraction of a point into the first line's fragment. Taking the
    /// first fragment it touched moved every line after the first up onto
    /// the line above, washing text that was not highlighted and leaving the
    /// highlighted text bare. The selection rects had the same trap, solved
    /// the same way in `selectionRect`.
    ///
    /// - Parameters:
    ///   - rect: the rect AppKit wants filled, in the text view's coordinates.
    ///   - lineFragments: candidate fragments, in the text container's
    ///     coordinates.
    ///   - containerInset: the text view's `textContainerInset`.
    static func owningFragment(for rect: NSRect, among lineFragments: [NSRect], containerInset: NSSize) -> Int? {
        var best: (index: Int, overlap: CGFloat)?
        for (index, lineFragment) in lineFragments.enumerated() {
            let fragment = lineFragment.offsetBy(dx: containerInset.width, dy: containerInset.height)
            let overlap = min(rect.maxY, fragment.maxY) - max(rect.minY, fragment.minY)
            guard overlap > 0, fragment.intersects(rect) else { continue }
            if best == nil || overlap > best!.overlap { best = (index, overlap) }
        }
        return best?.index
    }

    /// Every one of `lineFragments` that one incoming wash rect covers.
    ///
    /// One rect is not one line. As with a selection, AppKit describes a long
    /// wash with at most three rects: the first line, one block for every
    /// whole line in between, and the last. Issue #24 again: the block went to
    /// a single line, so a highlight over four lines or more was left bare in
    /// the middle. "Covers" is half a fragment, as in `selectionRect`, so a
    /// neighbour that rounding pokes into does not count.
    static func coveredFragments(for rect: NSRect, among lineFragments: [NSRect], containerInset: NSSize) -> [Int] {
        let covered = lineFragments.indices.filter { index in
            let fragment = lineFragments[index].offsetBy(dx: containerInset.width, dy: containerInset.height)
            let overlap = min(rect.maxY, fragment.maxY) - max(rect.minY, fragment.minY)
            return fragment.height > 0 && overlap >= fragment.height / 2 && fragment.intersects(rect)
        }
        if !covered.isEmpty { return covered }
        return owningFragment(for: rect, among: lineFragments, containerInset: containerInset).map { [$0] } ?? []
    }

    /// Whether one background call is a `.backgroundColor` attribute run —
    /// this class's entire reason to exist — rather than the text selection,
    /// which AppKit fills through the very same method.
    ///
    /// Issue #9. Selection rectangles arrive here as one call carrying one rect
    /// per line fragment, and a selection is supposed to fill its fragment:
    /// pulling it onto the baseline at text height collapses every selected
    /// line and repositions it, which is what the report described. Screen Edge
    /// looked right only because it never installs this layout manager.
    ///
    /// The test is "do the characters carry this colour", not "is this colour
    /// the selection colour", and the asymmetry is deliberate. A colour
    /// comparison fails from both ends: an unfocused view selects in
    /// `unemphasizedSelectedContentBackgroundColor` rather than
    /// `selectedTextBackgroundColor`, so the comparison misses real selections,
    /// and the system selection colour moves with the accent colour, so a
    /// highlight can coincide with it and lose its correction. Asking the text
    /// storage answers the question that actually matters and is immune to
    /// both: a selection's characters carry no `.backgroundColor` of their own.
    ///
    /// The whole range must carry it, not just the first character. A selection
    /// dragged out of a highlighted word starts inside that run, and reading
    /// only `charRange.location` would call it a wash and collapse it.
    static func isAttributeWash(charRange: NSRange, color: NSColor, textStorage: NSTextStorage) -> Bool {
        guard charRange.length > 0,
              charRange.location >= 0,
              charRange.location + charRange.length <= textStorage.length else { return false }

        var washed = true
        textStorage.enumerateAttribute(.backgroundColor, in: charRange) { value, _, stop in
            guard let runColor = value as? NSColor, runColor == color else {
                washed = false
                stop.pointee = true
                return
            }
        }
        return washed
    }

    /// The rects this manager will actually paint for one background call, or
    /// nil when the call is none of its business and belongs to `super`
    /// untouched.
    ///
    /// Split out of the override so a test can drive the real layout manager,
    /// over real laid-out text, and read back the decision. Everything the
    /// override does after this is `setFill` and a bezier path, which no test
    /// can see and no test needs to.
    func correctedBackgroundRects(for rects: [NSRect], charRange: NSRange, color: NSColor) -> [NSRect]? {
        guard let textStorage, textStorage.length > 0, !rects.isEmpty,
              Self.isAttributeWash(charRange: charRange, color: color, textStorage: textStorage) else { return nil }

        let glyphRange = self.glyphRange(forCharacterRange: charRange, actualCharacterRange: nil)
        let inset = firstTextView?.textContainerInset ?? .zero

        var fragments: [(rect: NSRect, glyphs: NSRange)] = []
        enumerateLineFragments(forGlyphRange: glyphRange) { fragmentRect, _, _, fragmentGlyphRange, _ in
            fragments.append((fragmentRect, fragmentGlyphRange))
        }

        var output: [NSRect] = []
        let lines = fragments.map(\.rect)
        for rect in rects {
            // One wash per line the rect covers. The font is the run's on
            // *that* line, not one font read once for the whole call: a wash
            // reaching a second line (a wrapped span, or a run crossing from a
            // heading into body text) used to be sized everywhere off the
            // first character, and inline code makes the same mistake within a
            // single line.
            let fitted = Self.coveredFragments(for: rect, among: lines, containerInset: inset).compactMap { index -> NSRect? in
                guard let font = self.font(forGlyphRange: fragments[index].glyphs, clampedTo: charRange) else { return nil }
                return Self.backgroundRect(
                    for: rect,
                    lineFragment: lines[index],
                    baselineOffset: self.location(forGlyphAt: fragments[index].glyphs.location).y,
                    containerInset: inset,
                    font: font
                )
            }
            output += fitted.isEmpty ? [rect] : fitted
        }
        return output
    }

    /// Snaps one incoming selection rect onto the line fragments it covers,
    /// with both vertical edges on the nearest device pixel. Returns nil when
    /// the rect covers none of `lineFragments`.
    ///
    /// The residue this exists for: AppKit's background pass rounds every
    /// selection rect out to whole points (`NSIntegralRect`) before handing it
    /// to `fillBackgroundRectArray`, but when the selection goes away
    /// `NSTextView` invalidates the exact line fragments, and the window server
    /// only grows those out to the next device pixel. With a line-height
    /// multiple the fragment edges are fractional (58.8pt, say), so the fill
    /// started at 58.0 and the redraw at 58.5: one pixel row of selection
    /// colour painted above the text and never painted over. The same happens
    /// at the bottom edge, and wherever a Cmd+B / Cmd+I edit leaves the
    /// selection on a line whose edges are fractional.
    ///
    /// One rect is not one line. AppKit describes a selection with at most
    /// three rects: the partial first line, one block for every whole line in
    /// between, and the partial last line (Cmd+A from the top of a note is a
    /// single block). The block must keep its full height, so the rect's top
    /// takes the top of the first fragment it covers and its bottom the bottom
    /// of the last. Snapping each rect onto just one fragment, the one it
    /// overlapped most, collapsed every middle block onto its tallest line,
    /// which is how the #9 regression came back.
    ///
    /// "Covers" means at least half of the fragment: the rounding out adds
    /// under a point, so a neighbouring fragment it pokes into never
    /// qualifies, while a fragment the rect really spans always does.
    /// Snapping each edge to the nearest pixel keeps the fill inside that
    /// redraw by construction, and the three rects meet on one shared edge
    /// instead of overlapping by a point (which doubled up a translucent
    /// selection colour). x and width stay AppKit's: the invalidation spans
    /// the whole fragment width, so horizontal rounding can never escape it.
    ///
    /// Pure, like `backgroundRect`, so the geometry is testable headless.
    ///
    /// - Parameters:
    ///   - rect: the rect AppKit wants filled, in the text view's coordinates.
    ///   - lineFragments: the selection's fragments, in the text container's
    ///     coordinates, in layout order.
    ///   - containerInset: the text view's `textContainerInset`.
    ///   - scale: device pixels per point of the window being drawn into.
    static func selectionRect(
        for rect: NSRect,
        lineFragments: [NSRect],
        containerInset: NSSize,
        scale: CGFloat
    ) -> NSRect? {
        var top: CGFloat?
        var bottom: CGFloat?
        for lineFragment in lineFragments {
            let fragment = lineFragment.offsetBy(dx: containerInset.width, dy: containerInset.height)
            let overlap = min(rect.maxY, fragment.maxY) - max(rect.minY, fragment.minY)
            guard fragment.height > 0, overlap >= fragment.height / 2 else { continue }
            top = min(top ?? fragment.minY, fragment.minY)
            bottom = max(bottom ?? fragment.maxY, fragment.maxY)
        }
        guard let top, let bottom else { return nil }
        let pixels = max(1, scale)
        let minY = (top * pixels).rounded() / pixels
        let maxY = (bottom * pixels).rounded() / pixels
        return NSRect(x: rect.minX, y: minY, width: rect.width, height: maxY - minY)
    }

    /// Every rect this manager fills for one background call: a wash's
    /// baseline correction, or, for anything else (the selection, find
    /// matches), AppKit's rects snapped onto their fragments by
    /// `selectionRect`. A rect that matches no fragment, which only an
    /// unusual caller could produce, is left exactly as it came.
    func paintedBackgroundRects(for rects: [NSRect], charRange: NSRange, color: NSColor, scale: CGFloat) -> [NSRect] {
        correctedBackgroundRects(for: rects, charRange: charRange, color: color)
            ?? alignedSelectionRects(for: rects, charRange: charRange, scale: scale)
    }

    /// The non-wash half of `paintedBackgroundRects`, split out so the
    /// override, which has already asked whether the call is a wash, does not
    /// walk the attribute runs a second time.
    private func alignedSelectionRects(for rects: [NSRect], charRange: NSRange, scale: CGFloat) -> [NSRect] {
        guard let textStorage, textStorage.length > 0, charRange.length > 0 else { return rects }

        let inset = firstTextView?.textContainerInset ?? .zero
        // Every fragment the rects reach, not only the ones `charRange` names:
        // a partial redraw can hand over a clipped range with rects that still
        // span whole lines, and a block must not lose the lines outside it.
        var glyphRange = self.glyphRange(forCharacterRange: charRange, actualCharacterRange: nil)
        if let container = textContainers.first {
            let reach = rects.reduce(NSRect.null) { $0.union($1) }
                .offsetBy(dx: -inset.width, dy: -inset.height)
            glyphRange = NSUnionRange(glyphRange, self.glyphRange(forBoundingRectWithoutAdditionalLayout: reach, in: container))
        }
        var fragments: [NSRect] = []
        enumerateLineFragments(forGlyphRange: glyphRange) { fragmentRect, _, _, _, _ in
            fragments.append(fragmentRect)
        }
        // The empty line after a trailing newline has no glyphs, so it is not
        // enumerated, yet Cmd+A selects it.
        if extraLineFragmentTextContainer != nil, extraLineFragmentRect.height > 0 {
            fragments.append(extraLineFragmentRect)
        }
        return rects.map { rect in
            Self.selectionRect(for: rect, lineFragments: fragments, containerInset: inset, scale: scale) ?? rect
        }
    }

    /// The font of the washed run where it enters one line fragment.
    ///
    /// A fragment can start before the washed range does — the run may begin
    /// mid-line — so the lookup is clamped into `charRange`, which is the span
    /// actually being painted.
    private func font(forGlyphRange fragmentGlyphRange: NSRange, clampedTo charRange: NSRange) -> NSFont? {
        guard let textStorage, textStorage.length > 0 else { return nil }
        let fragmentStart = characterIndexForGlyph(at: fragmentGlyphRange.location)
        let lower = max(charRange.location, fragmentStart)
        let upper = max(charRange.location, charRange.location + charRange.length - 1)
        let index = min(max(0, min(lower, upper)), textStorage.length - 1)
        return textStorage.attribute(.font, at: index, effectiveRange: nil) as? NSFont
    }

    override func fillBackgroundRectArray(
        _ rectArray: UnsafePointer<NSRect>,
        count rectCount: Int,
        forCharacterRange charRange: NSRange,
        color: NSColor
    ) {
        var incoming: [NSRect] = []
        incoming.reserveCapacity(rectCount)
        for index in 0..<rectCount { incoming.append(rectArray[index]) }

        guard let corrected = correctedBackgroundRects(for: incoming, charRange: charRange, color: color) else {
            // The selection (and find matches) still fill through `super`, at
            // full fragment height, exactly as issue #9 needs; only their
            // vertical edges move, onto the pixels AppKit will redraw when
            // the selection is cleared. See `selectionRect`.
            let scale = firstTextView?.window?.backingScaleFactor ?? 1
            let aligned = alignedSelectionRects(for: incoming, charRange: charRange, scale: scale)
            aligned.withUnsafeBufferPointer { buffer in
                guard let base = buffer.baseAddress else { return }
                super.fillBackgroundRectArray(base, count: buffer.count, forCharacterRange: charRange, color: color)
            }
            return
        }

        color.setFill()
        // One path, one fill. The padding makes the rects of a wrapped wash
        // overlap where its lines meet, and filling each rect on its own
        // painted the translucent colour twice there: a darker stripe between
        // the lines. Filled together, the overlap is covered once.
        let path = NSBezierPath()
        for rect in corrected {
            // A hair of padding so the wash reads as a surface behind the text
            // rather than a box clamped to its bounding rect.
            let padded = rect.insetBy(dx: -1.5, dy: -1)
            path.append(NSBezierPath(roundedRect: padded, xRadius: 3, yRadius: 3))
        }
        path.windingRule = .nonZero
        path.fill()
    }
}
