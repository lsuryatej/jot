import AppKit

/// Long links shown as their domain, and opening them.
extension ChecklistTextView {
    // MARK: - Links

    /// Whether `match` is currently drawn in full.
    func isExpanded(_ match: LinkMatch) -> Bool {
        revealsLinkAtSelection && selectionTouches(match.range)
    }

    /// The caret counts as touching a link from its first character through
    /// the position just past its last, so End on a link keeps it open for
    /// appending.
    func selectionTouches(_ range: NSRange) -> Bool {
        let selection = selectedRange()
        if selection.length == 0 {
            return selection.location >= range.location && selection.location <= NSMaxRange(range)
        }
        return NSIntersectionRange(selection, range).length > 0
    }

    var expandedLinkRanges: [NSRange] {
        linkMatches.filter(isExpanded).map(\.range)
    }

    func recomputeLinkMatches(editedRange: NSRange? = nil, delta: Int = 0) {
        // Overriding an NSTextView designated initializer to wire this up
        // once broke the plain `ChecklistTextView()` initializer every
        // production call site relies on — Swift stops synthesizing a
        // subclass's other inherited initializers as soon as one designated
        // initializer is overridden. Wiring it lazily here, idempotently,
        // sidesteps that entirely.
        if layoutManager?.delegate !== self { layoutManager?.delegate = self }
        guard !isCodeMode else { linkMatches = []; return }
        let text = parsedText as String
        if let editedRange {
            linkMatches = LinkShrink.updating(linkMatches, in: text, editedRange: editedRange, delta: delta)
        } else {
            linkMatches = LinkShrink.matches(in: text)
        }
    }

    /// Folds every collapsed link's scheme and path out of the glyph stream
    /// entirely, rather than just coloring them invisible: color alone would
    /// still reserve their full width, leaving a blank gap where the hidden
    /// text used to be instead of actually shortening the line.
    ///
    /// This only sets the visible styling and forces glyphs to regenerate;
    /// which characters actually fold away is decided in
    /// `layoutManager(_:shouldGenerateGlyphs:...)` below, at the moment
    /// glyphs are built. Setting `notShownAttribute` directly here instead
    /// looked like it worked — it survives right up until the next layout
    /// pass silently regenerates those glyphs from scratch and the flag is
    /// gone, since nothing else tells AppKit which glyphs should stay hidden
    /// once it decides to rebuild them.
    ///
    /// `range` limits both the restyle and the glyph invalidation to the
    /// characters that changed (a link opening or folding, one edited line),
    /// so the rest of the note is not re-laid out; nil means the whole note.
    func applyLinkFolding(in range: NSRange? = nil) {
        guard let layoutManager, let textStorage else { return }
        let ns = textStorage.string as NSString
        let whole = NSRange(location: 0, length: ns.length)
        let target = range.map { NSIntersectionRange($0, whole) } ?? whole

        textStorage.beginEditing()
        for match in linkMatches {
            guard match.range.location + match.range.length <= ns.length else { continue }
            guard range == nil || NSIntersectionRange(match.range, target).length > 0 else { continue }
            let isExpanded = self.isExpanded(match)

            textStorage.addAttributes(
                [
                    .foregroundColor: ink.link,
                    .underlineStyle: NSUnderlineStyle.single.rawValue,
                    .underlineColor: ink.link,
                ],
                range: isExpanded ? match.range : match.displayRange
            )
        }

        textStorage.endEditing()
        layoutManager.invalidateGlyphs(forCharacterRange: target, changeInLength: 0, actualCharacterRange: nil)
        layoutManager.invalidateLayout(forCharacterRange: target, actualCharacterRange: nil)
    }

    /// The match under `point`, hit-testing only the part currently on
    /// screen: the domain while collapsed, the whole URL once expanded.
    func linkMatch(at point: NSPoint) -> LinkMatch? {
        guard let layoutManager, let textContainer else { return nil }
        let ns = string as NSString

        for match in linkMatches {
            guard match.range.location + match.range.length <= ns.length else { continue }
            let isExpanded = self.isExpanded(match)
            let hitRange = isExpanded ? match.range : match.displayRange

            let glyphRange = layoutManager.glyphRange(forCharacterRange: hitRange, actualCharacterRange: nil)
            guard glyphRange.length > 0 else { continue }
            var rect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
            rect.origin.x += textContainerInset.width
            rect.origin.y += textContainerInset.height
            if rect.contains(point) { return match }
        }
        return nil
    }

    /// The URL of whatever link is drawn under `point`, shrunk or not, or nil.
    /// Hit-tests the glyphs actually on screen, so the empty margin past the
    /// end of a line that happens to end in a link is not the link.
    func openableLink(at point: NSPoint) -> URL? {
        guard !isCodeMode, let layoutManager, let textContainer else { return nil }
        let ns = string as NSString
        guard ns.length > 0 else { return nil }

        // A collapsed link's hidden characters have no glyph width, so its
        // visible domain is the part to hit-test; `linkMatch` does exactly that.
        let index: Int
        if let match = linkMatch(at: point) {
            index = match.displayRange.location
        } else {
            let inContainer = NSPoint(
                x: point.x - textContainerInset.width,
                y: point.y - textContainerInset.height
            )
            let glyph = layoutManager.glyphIndex(for: inContainer, in: textContainer)
            guard glyph < layoutManager.numberOfGlyphs else { return nil }
            let glyphRect = layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: textContainer)
            guard glyphRect.contains(inContainer) else { return nil }
            index = layoutManager.characterIndexForGlyph(at: glyph)
        }
        return LinkShrink.link(containing: index, in: parsedText as String)?.url
    }

    /// Whether the pointer should be the pointing hand: Cmd held over a link
    /// Cmd+click would actually open.
    func wantsLinkCursor(at point: NSPoint, modifiers: NSEvent.ModifierFlags) -> Bool {
        guard modifiers.contains(.command), let url = openableLink(at: point) else { return false }
        return LinkShrink.isSafeToOpen(url)
    }
}
