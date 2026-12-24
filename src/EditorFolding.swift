import AppKit

/// Keeps markers and link paths out of the line while the text keeps them.
extension ChecklistTextView: NSLayoutManagerDelegate {
    /// Whether `characterIndex` falls inside a currently-collapsed link's
    /// hidden zone (the scheme and path around the domain that stays
    /// visible) or inside a heading's folded marker. Both re-derive from
    /// state kept fresh by the styling pass, since this runs during glyph
    /// generation, not on every keystroke.
    private func isCharacterFolded(_ characterIndex: Int, in text: NSString) -> Bool {
        for range in headingMarkers where NSLocationInRange(characterIndex, range) {
            return true
        }
        for range in highlightMarkers where NSLocationInRange(characterIndex, range) {
            return true
        }
        for range in emphasisMarkers where NSLocationInRange(characterIndex, range) {
            return true
        }
        for match in linkMatches {
            guard match.range.location + match.range.length <= text.length else { continue }
            guard characterIndex >= match.range.location, characterIndex < match.range.location + match.range.length else { continue }
            if isExpanded(match) { return false }
            let displayStart = match.displayRange.location
            let displayEnd = displayStart + match.displayRange.length
            return characterIndex < displayStart || characterIndex >= displayEnd
        }
        return false
    }

    /// The hook that actually makes folding stick: called every time AppKit
    /// (re)builds glyphs for a range, so a hidden character stays hidden
    /// across any future invalidation, not just the moment this happened to
    /// run once.
    func layoutManager(
        _ layoutManager: NSLayoutManager,
        shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>,
        properties: UnsafePointer<NSLayoutManager.GlyphProperty>,
        characterIndexes: UnsafePointer<Int>,
        font: NSFont,
        forGlyphRange glyphRange: NSRange
    ) -> Int {
        // The marker arrays are already emptied for a code block by the
        // styling pass; the explicit guard says so at the point it matters,
        // since folding a character out of code would hide real content.
        guard !isCodeMode else { return 0 }
        guard !linkMatches.isEmpty || !headingMarkers.isEmpty || !highlightMarkers.isEmpty || !emphasisMarkers.isEmpty
                || !imageAtoms.isEmpty,
              let textStorage else { return 0 }
        let ns = textStorage.string as NSString

        var mutableProperties = Array(UnsafeBufferPointer(start: properties, count: glyphRange.length))
        var foldedOffsets: [Int] = []
        // An image's hidden markdown is laid out the same way, with one
        // difference made in `shouldUse` below: its first character keeps
        // the picture's width, so the caret before and after it lands on
        // the picture's edges.
        for i in 0..<glyphRange.length
        where isCharacterFolded(characterIndexes[i], in: ns) || imageAtom(at: characterIndexes[i]) != nil {
            // A control character, not `.null`: the typesetter skips null
            // glyphs outright, so a folded run at the start of a line was
            // never placed in that line at all. It got swept onto the end of
            // the previous line's fragment, which put the caret up there on a
            // fresh `# ` line and cost every heading after the first its
            // spacing above, since its fragment no longer started the
            // paragraph (#14). A control character is laid out where it
            // stands; `shouldUse` below gives it zero width.
            mutableProperties[i] = .controlCharacter
            foldedOffsets.append(i)
        }
        guard !foldedOffsets.isEmpty else { return 0 }

        layoutManager.setGlyphs(
            glyphs,
            properties: mutableProperties,
            characterIndexes: characterIndexes,
            font: font,
            forGlyphRange: glyphRange
        )
        // Zero advancement (from `shouldUse` below) collapses the width;
        // `notShownAttribute` keeps the glyph from ever being drawn, and it
        // can only be set once the glyph exists — which, now that
        // `setGlyphs` above has just created it, it does.
        for offset in foldedOffsets {
            layoutManager.setNotShownAttribute(true, forGlyphAt: glyphRange.location + offset)
        }
        return glyphRange.length
    }

    /// Folded markers arrive here as control characters (see above), and
    /// this is where they lose their width: zero advancement keeps each one
    /// in its own line fragment, at its own position, taking no room.
    /// Real control characters (newlines, tabs) keep AppKit's own action.
    func layoutManager(
        _ layoutManager: NSLayoutManager,
        shouldUse action: NSLayoutManager.ControlCharacterAction,
        forControlCharacterAt charIndex: Int
    ) -> NSLayoutManager.ControlCharacterAction {
        guard !isCodeMode, let textStorage else { return action }
        let ns = textStorage.string as NSString
        guard charIndex < ns.length else { return action }
        // A line break is never folded: `isCharacterFolded` never claims
        // one, but guard anyway since breaking a line is the one action
        // that must survive whatever the marker ranges say.
        if action.contains(.paragraphBreak) || action.contains(.lineBreak) { return action }
        if let atom = imageAtom(at: charIndex) {
            return charIndex == atom.range.location ? .whitespace : .zeroAdvancement
        }
        return isCharacterFolded(charIndex, in: ns) ? .zeroAdvancement : action
    }

    /// The width of an image's one wide glyph: the picture's. Only image
    /// references are given the whitespace action, so nothing else asks.
    func layoutManager(
        _ layoutManager: NSLayoutManager,
        boundingBoxForControlGlyphAt glyphIndex: Int,
        for textContainer: NSTextContainer,
        proposedLineFragment proposedRect: NSRect,
        glyphPosition: NSPoint,
        characterIndex charIndex: Int
    ) -> NSRect {
        guard let atom = imageAtom(at: charIndex), charIndex == atom.range.location else {
            return NSRect(origin: glyphPosition, size: .zero)
        }
        return NSRect(x: glyphPosition.x, y: 0, width: atom.size.width, height: 1)
    }
}
