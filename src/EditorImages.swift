import AppKit

/// Where inline images sit, how big they are, and how a selected one looks.
extension ChecklistTextView {
    // MARK: - Pure geometry (extracted for the headless tests)

    /// The smallest an image may be dragged down to: below this the resize
    /// handles would be smaller than the cursor itself.
    static let minimumImageWidth: CGFloat = 48

    /// The width an in-progress image resize should preview, given where the
    /// drag started and where it is now. One-sided on purpose — images may
    /// grow without limit but never shrink past the minimum.
    /// `maximum` is the room left on the image's line: a picture is never
    /// drawn wider than its column, so a width past it would only be
    /// written to the file and never seen.
    static func resizedWidth(
        from startX: CGFloat,
        to x: CGFloat,
        starting startWidth: CGFloat,
        maximum: CGFloat = .greatestFiniteMagnitude
    ) -> CGFloat {
        max(minimumImageWidth, min(maximum, startWidth + (x - startX)))
    }

    /// How far the pointer has to travel sideways before a press on an
    /// image is a resize rather than a click. A hand never releases exactly
    /// where it pressed, and a click must place the caret, not nudge the
    /// width by a point and rewrite the markdown.
    static let resizeDragThreshold: CGFloat = 3

    static func isResizeDrag(from start: NSPoint, to point: NSPoint) -> Bool {
        abs(point.x - start.x) >= resizeDragThreshold
    }

    /// How far past a picture's right edge a press still grabs it to resize.
    /// The edge is where a resize is reached for, and a press that lands a
    /// point outside it used to start a text selection.
    static let resizeHandleOverhang: CGFloat = 6

    // MARK: - Inline images

    struct PlacedImage {
        let image: NSImage
        let markdownRange: NSRange
        let rect: NSRect
        /// On a checked checklist item: drawn faded, the way the item's
        /// text is greyed and struck through.
        var isDimmed = false
    }

    /// Where each image reference lands on screen, derived fresh from layout.
    /// The characters inside the visible part of the view.
    ///
    /// Drawing helpers ask the layout manager about these only. Asking about
    /// every line in the note (each math result's line rect, each image's
    /// bounds, `numberOfGlyphs`) forced AppKit to regenerate glyphs and lay
    /// out the whole note after every keystroke, which in a 3,000-line note
    /// was most of the time typing took. AppKit's own drawing only ever
    /// touches what's on screen; these now do the same.
    func visibleCharacterRange() -> NSRange {
        guard let layoutManager, let textContainer, let textStorage else { return NSRange(location: 0, length: 0) }
        var rect = visibleRect
        rect.origin.x -= textContainerInset.width
        rect.origin.y -= textContainerInset.height
        let glyphs = layoutManager.glyphRange(forBoundingRect: rect, in: textContainer)
        let chars = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        // Widen to whole lines so a result or image on a partly visible line
        // is still found.
        let ns = textStorage.string as NSString
        guard chars.location <= ns.length else { return chars }
        return ns.lineRange(for: NSRange(location: chars.location, length: min(chars.length, ns.length - chars.location)))
    }

    func placedImages() -> [PlacedImage] {
        guard let textStorage else { return [] }
        let ns = textStorage.string as NSString
        // From the top down to the bottom of the visible area, not the whole
        // note: asking the layout manager about every image forced glyph
        // generation and layout of everything below the caret after each
        // keystroke. An image hangs below its markdown line, so one whose line
        // has scrolled just above the top can still be on screen; nothing
        // below the visible area is asked about.
        let visible = visibleCharacterRange()
        let scan = NSRange(location: 0, length: min(ns.length, NSMaxRange(visible)))
        return loadedImageReferences(touching: scan).compactMap(placedImage(for:))
    }

    /// Where one loaded reference's image is drawn: at the reference's first
    /// glyph, at its display width.
    func placedImage(for loaded: LoadedImageReference) -> PlacedImage? {
        guard let layoutManager, let textContainer else { return nil }
        let glyphRange = layoutManager.glyphRange(forCharacterRange: loaded.markdownRange, actualCharacterRange: nil)
        var rect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
        rect.origin.x += textContainerInset.width
        rect.origin.y += textContainerInset.height

        let aspect = loaded.image.size.height / max(1, loaded.image.size.width)
        var width = loaded.reference.width ?? Attachments.defaultWidth(for: loaded.image)
        if let atom = imageAtom(at: loaded.markdownRange.location), atom.range == loaded.markdownRange {
            width = atom.size.width
        }
        if let previewWidth, resizingRange == loaded.markdownRange { width = previewWidth }
        let line = (textStorage?.string as NSString?)?.substring(with: loaded.lineRange) ?? ""
        return PlacedImage(
            image: loaded.image,
            markdownRange: loaded.markdownRange,
            rect: NSRect(x: rect.minX, y: rect.minY, width: width, height: width * aspect),
            isDimmed: Checklist.item(in: line)?.isChecked == true
        )
    }

    // MARK: - Selected images

    /// A selected image is tinted over its picture, the way an attachment is
    /// in any Mac text view, never shown as a text selection band: the band
    /// belongs to text, and under an image it only ever framed the line's
    /// empty foot (and, before the glyphs were hidden, the path itself).
    var imageSelectionTint: NSColor {
        let focused = window?.isKeyWindow == true && window?.firstResponder === self
        return (focused ? NSColor.selectedContentBackgroundColor : NSColor.unemphasizedSelectedContentBackgroundColor)
            .withAlphaComponent(0.4)
    }

    static func isImage(_ placed: PlacedImage, coveredBy ranges: [NSRange]) -> Bool {
        ranges.contains { NSIntersectionRange($0, placed.markdownRange) == placed.markdownRange }
    }

    /// Where a tint is drawn for the current selection: every image it
    /// covers whole.
    func selectedImageRects() -> [NSRect] {
        let selected = selectedRanges.map(\.rangeValue)
        guard selected.contains(where: { $0.length > 0 }) else { return [] }
        return placedImages().filter { Self.isImage($0, coveredBy: selected) }.map(\.rect)
    }

    /// Whether the selection is images and nothing else (spaces between
    /// them aside), so no text band should be painted at all.
    private func selectionIsOnlyImages() -> Bool {
        guard let textStorage else { return false }
        let ns = textStorage.string as NSString
        let selected = selectedRanges.map(\.rangeValue).filter { $0.length > 0 }
        guard !selected.isEmpty else { return false }
        for range in selected where NSMaxRange(range) <= ns.length {
            var index = range.location
            var sawImage = false
            while index < NSMaxRange(range) {
                if let atom = imageAtom(at: index) {
                    sawImage = true
                    index = NSMaxRange(atom.range)
                    continue
                }
                let character = ns.character(at: index)
                guard character == 0x20 || character == 0x09 else { return false }
                index += 1
            }
            if !sawImage { return false }
        }
        return true
    }

    /// Repaints the tints that came or went with a selection change and
    /// switches the band off for an image-only selection. Layout cannot be
    /// asked for mid-edit, so a change arriving inside one is handled once
    /// the edit closes.
    func refreshImageSelection() {
        guard textStorage?.editedMask.isEmpty ?? true else {
            DispatchQueue.main.async { [weak self] in self?.refreshImageSelection() }
            return
        }
        let now = selectedImageRects()
        for rect in tintedImageRects + now {
            setNeedsDisplay(rect.insetBy(dx: -1, dy: -1))
        }
        tintedImageRects = now

        var attributes = selectedTextAttributes
        if selectionIsOnlyImages() {
            if hiddenSelectionBackground == nil {
                hiddenSelectionBackground = attributes[.backgroundColor] as? NSColor ?? .selectedTextBackgroundColor
                attributes[.backgroundColor] = NSColor.clear
                selectedTextAttributes = attributes
            }
        } else if let restored = hiddenSelectionBackground {
            hiddenSelectionBackground = nil
            attributes[.backgroundColor] = restored
            selectedTextAttributes = attributes
        }
    }

    /// An image line is given the height of its image, and the markdown
    /// that produced it is painted out. The characters are still there on
    /// disk, but the editor treats the whole reference as one character (see
    /// "Images as single characters"), so a caret can never sit inside the
    /// hidden path. A list item whose body is an image (`- [ ] ![](…)`,
    /// `- `, `1. `) is styled the same way: its marker, then its picture.
    func styleImages(onLine line: String, lineRange: NSRange, in textStorage: NSTextStorage) {
        let references = Attachments.references(in: line)
        guard !references.isEmpty else { return }
        var tallest: CGFloat = 0
        for reference in references {
            let range = NSRange(
                location: lineRange.location + reference.range.location,
                length: reference.range.length
            )
            guard let atom = imageAtom(at: range.location), atom.range == range else { continue }
            tallest = max(tallest, atom.size.height)
            textStorage.addAttribute(.foregroundColor, value: NSColor.clear, range: range)
        }
        guard tallest > 0 else { return }
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = tallest + 6
        style.maximumLineHeight = tallest + 6
        // The hidden markdown takes only the picture's width (see
        // `shouldGenerateGlyphs`) and the picture is fitted to the column,
        // so a reference no longer wraps. Before that, min/max line height,
        // which applies to every fragment of a paragraph, gave each wrapped
        // piece of invisible markdown its own image-tall line: a blank gap
        // under the picture (issue #10). A line holding nothing but
        // references, or a list item holding nothing but them, is still
        // clipped to one line as a guarantee. A line mixing text and an image
        // keeps wrapping so its visible text is never cut.
        if Self.isImageOnlyLine(line, references: references) || Self.isImageOnlyItem(line) {
            style.lineBreakMode = .byClipping
        }
        textStorage.addAttribute(.paragraphStyle, value: style, range: lineRange)
    }

    /// The body of a list item line (checkbox, numbered or `- ` bullet), or
    /// nil for a line that is not one.
    static func listItemBody(of line: String) -> String? {
        if let item = Checklist.item(in: line) { return item.body }
        if let item = OrderedList.item(in: line) { return item.body }
        if let item = Bullet.item(in: line) { return item.body }
        return nil
    }

    /// Whether `line` is a list item whose body is images and nothing else.
    static func isImageOnlyItem(_ line: String) -> Bool {
        guard let body = listItemBody(of: line) else { return false }
        return isImageOnlyLine(body, references: Attachments.references(in: body))
    }

    /// What Return at the end of the item `line` inserts to start the next
    /// item, from the same rules Return itself follows; nil when `line` is
    /// not an item.
    static func nextItemInsertion(after line: String) -> String? {
        // Asked of a copy with a body, so an empty item continues rather
        // than exiting the list.
        let probe = line + "x"
        if case .continueList(let insertion)? = OrderedList.newline(inLine: probe) { return insertion }
        if case .continueList(let insertion)? = Checklist.newline(inLine: probe) { return insertion }
        if case .continueList(let insertion)? = Bullet.newline(inLine: probe) { return insertion }
        return nil
    }

    /// Whether `line` holds nothing but image references (and whitespace).
    static func isImageOnlyLine(_ line: String, references: [ImageReference]) -> Bool {
        guard !references.isEmpty else { return false }
        let remainder = NSMutableString(string: line)
        for reference in references.sorted(by: { $0.range.location > $1.range.location }) {
            remainder.deleteCharacters(in: reference.range)
        }
        return (remainder as String).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Double-clicking inside an image's hidden markdown selects the whole
    /// reference. Selecting one word of an invisible path highlighted a sliver
    /// of blank space under the image and was never what anyone meant.
    override func selectionRange(forProposedRange proposedCharRange: NSRange, granularity: NSSelectionGranularity) -> NSRange {
        let proposed = super.selectionRange(forProposedRange: proposedCharRange, granularity: granularity)
        guard granularity == .selectByWord, let textStorage else { return proposed }
        let ns = textStorage.string as NSString
        guard proposedCharRange.location <= ns.length else { return proposed }
        let lineRange = ns.lineRange(for: NSRange(location: proposedCharRange.location, length: 0))
        for reference in Attachments.references(in: ns.substring(with: lineRange)) {
            let markdownRange = NSRange(location: lineRange.location + reference.range.location, length: reference.range.length)
            guard NSLocationInRange(proposedCharRange.location, markdownRange),
                  cachedImage(at: reference.path) != nil else { continue }
            return NSUnionRange(markdownRange, proposedCharRange)
        }
        return proposed
    }

    /// One loaded image reference as layout sees it: the characters of its
    /// markdown and the size its picture is drawn at. Recomputed by every
    /// styling pass; read by glyph generation, which gives the reference's
    /// first glyph the picture's width and every other glyph none, so the
    /// hidden markdown takes exactly the room the picture does.
    struct ImageAtom {
        let range: NSRange
        let image: NSImage
        let size: NSSize
    }

    /// The atom whose characters include `characterIndex`.
    func imageAtom(at characterIndex: Int) -> ImageAtom? {
        imageAtoms.first { NSLocationInRange(characterIndex, $0.range) }
    }

    /// The width of the text column, which no picture is drawn wider than.
    var imageColumnWidth: CGFloat {
        guard let textContainer else { return .greatestFiniteMagnitude }
        return textContainer.size.width - 2 * textContainer.lineFragmentPadding
    }

    /// Every loaded reference in the note, sized: its own width, or its
    /// image's natural one, fitted into what is left of the column after
    /// whatever precedes it on its line (a list marker, say). A picture
    /// wider than the column would push its line past the edge, and a list
    /// item would wrap the picture away from its marker.
    func computeImageAtoms() -> [ImageAtom] {
        guard let textStorage else { return [] }
        let ns = textStorage.string as NSString
        var atoms: [ImageAtom] = []
        var lineStart = -1
        var used: CGFloat = 0
        var measuredTo = 0
        for loaded in loadedImageReferences(touching: NSRange(location: 0, length: ns.length)) {
            if loaded.lineRange.location != lineStart {
                lineStart = loaded.lineRange.location
                used = 0
                measuredTo = lineStart
            }
            let before = NSRange(location: measuredTo, length: loaded.markdownRange.location - measuredTo)
            if before.length > 0 {
                used += textStorage.attributedSubstring(from: before).size().width
            }
            let natural = loaded.reference.width ?? Attachments.defaultWidth(for: loaded.image)
            // A point of slack so rounding can never wrap a picture that
            // exactly fills the column onto a line of its own.
            // A view not yet given its size (a fresh editor has a zero frame
            // until the scroll view lays it out) fits nothing: its pictures
            // keep their own width until `setFrameSize` refits them.
            let column = imageColumnWidth
            let room = column > 48 ? column - used - 1 : .greatestFiniteMagnitude
            let width = max(min(natural, room), min(natural, 24))
            let aspect = loaded.image.size.height / max(1, loaded.image.size.width)
            atoms.append(ImageAtom(
                range: loaded.markdownRange,
                image: loaded.image,
                size: NSSize(width: width, height: width * aspect)
            ))
            used += width
            measuredTo = NSMaxRange(loaded.markdownRange)
        }
        return atoms
    }

    /// Images are re-fitted when the column changes width. Deferred: the
    /// frame changes in the middle of layout, where the text storage must
    /// not be edited, and only when a fitted size actually changes, so a
    /// window resize does not restyle a note whose pictures already fit.
    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = abs(newSize.width - frame.width) > 0.5
        super.setFrameSize(newSize)
        guard widthChanged, !imageAtoms.isEmpty else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isStyling else { return }
            let refitted = self.computeImageAtoms()
            let changed = refitted.count != self.imageAtoms.count
                || zip(refitted, self.imageAtoms).contains { $0.range != $1.range || $0.size != $1.size }
            if changed { self.applyChecklistStyling() }
        }
    }
}
