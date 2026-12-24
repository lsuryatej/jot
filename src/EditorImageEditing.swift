import AppKit

/// Images behaving as single characters: selecting, typing beside, deleting and resizing them.
extension ChecklistTextView {
    // MARK: - Images as single characters

    /// An image reference whose file loads, so it is drawn as a picture.
    struct LoadedImageReference {
        let reference: ImageReference
        let image: NSImage
        /// The whole `![320](path)` run, in string coordinates.
        let markdownRange: NSRange
        /// Whether its line holds nothing but image references.
        let isAloneOnLine: Bool
        /// Whether its line is a list item whose body is nothing but image
        /// references: the picture is that item's content.
        var isAloneInItem = false
        /// Its line, without the trailing newline.
        let lineRange: NSRange
    }

    /// Loaded image references on the lines touching `range`.
    ///
    /// These are the ones drawn as pictures over clear markdown, so they are
    /// the ones that must act like one attachment character: the characters
    /// underneath are invisible, and a caret among them edits a path the user
    /// cannot see. A reference whose file does not load shows its markdown
    /// and stays ordinary text, so it can be fixed.
    func loadedImageReferences(touching range: NSRange) -> [LoadedImageReference] {
        guard let textStorage else { return [] }
        let ns = textStorage.string as NSString
        guard ns.length > 0 else { return [] }
        let lines = ns.lineRange(for: clamped(range))
        var loaded: [LoadedImageReference] = []
        ns.enumerateSubstrings(in: lines, options: [.byLines]) { line, lineRange, _, _ in
            guard let line, line.contains("![") else { return }
            let references = Attachments.references(in: line)
            let alone = Self.isImageOnlyLine(line, references: references)
            for reference in references {
                guard let image = self.cachedImage(at: reference.path) else { continue }
                loaded.append(LoadedImageReference(
                    reference: reference,
                    image: image,
                    markdownRange: NSRange(location: lineRange.location + reference.range.location, length: reference.range.length),
                    isAloneOnLine: alone,
                    isAloneInItem: !alone && Self.isImageOnlyItem(line),
                    lineRange: lineRange
                ))
            }
        }
        return loaded
    }

    func cachedImage(at path: String) -> NSImage? {
        let key = Attachments.directoryURL().deletingLastPathComponent().appendingPathComponent(path).path
        if let hit = imageCache[key] { return hit }
        guard let image = Attachments.image(at: path) else { return nil }
        imageCache[key] = image
        return image
    }

    /// `proposed`, adjusted so no edge of it falls inside a loaded image
    /// reference.
    ///
    /// A caret inside goes to an edge. Arrow keys come from one edge and so
    /// jump to the other, which is what Left and Right over an attachment do
    /// in any Mac text view. Anything else (a click, Up or Down, a caret
    /// set in code) goes to the edge nearer the proposed point, judged by the
    /// middle of the drawn image rather than the middle of the hidden text,
    /// since the image is what the user is looking at.
    ///
    /// A selection with an end inside grows to cover the whole reference,
    /// except when the previous selection already covered it: then that end
    /// is shrinking back across the image (Shift-Left after Shift-Right), and
    /// it lets go of the whole reference instead of getting stuck on it.
    func atomicSelection(_ proposed: NSRange, previous: NSRange, fromClick: Bool) -> NSRange {
        let atoms = loadedImageReferences(touching: proposed)
        guard !atoms.isEmpty else { return proposed }
        func inside(_ index: Int, _ atom: NSRange) -> Bool {
            index > atom.location && index < NSMaxRange(atom)
        }

        if proposed.length == 0 {
            guard let atom = atoms.first(where: { inside(proposed.location, $0.markdownRange) }) else { return proposed }
            let start = atom.markdownRange.location
            let end = NSMaxRange(atom.markdownRange)
            if !fromClick, previous.length == 0 {
                if previous.location == start { return NSRange(location: end, length: 0) }
                if previous.location == end { return NSRange(location: start, length: 0) }
            }
            return NSRange(location: nearerEdge(of: atom, to: proposed.location), length: 0)
        }

        var lower = proposed.location
        var upper = NSMaxRange(proposed)
        for atom in atoms.map(\.markdownRange) {
            let lowerInside = inside(lower, atom)
            let upperInside = inside(upper, atom)
            guard lowerInside || upperInside else { continue }
            if previous.length > 0, NSIntersectionRange(previous, atom) == atom {
                let shrunkLower = lowerInside ? NSMaxRange(atom) : lower
                let shrunkUpper = upperInside ? atom.location : upper
                if shrunkLower <= shrunkUpper {
                    lower = shrunkLower
                    upper = shrunkUpper
                    continue
                }
            }
            if lowerInside { lower = atom.location }
            if upperInside { upper = NSMaxRange(atom) }
        }
        return NSRange(location: lower, length: upper - lower)
    }

    /// `range` grown so it never cuts a loaded reference in half. What a
    /// deletion is widened to.
    func rangeCoveringWholeImages(_ range: NSRange) -> NSRange {
        var lower = range.location
        var upper = NSMaxRange(range)
        for atom in loadedImageReferences(touching: range).map(\.markdownRange) {
            if lower > atom.location && lower < NSMaxRange(atom) { lower = atom.location }
            if upper > atom.location && upper < NSMaxRange(atom) { upper = NSMaxRange(atom) }
        }
        return NSRange(location: lower, length: upper - lower)
    }

    /// The edge of `atom` nearer `location`, measured against the middle of
    /// the drawn image. Falls back to the middle of the text while the
    /// storage is mid-edit, when layout cannot be asked for.
    private func nearerEdge(of atom: LoadedImageReference, to location: Int) -> Int {
        let start = atom.markdownRange.location
        let end = NSMaxRange(atom.markdownRange)
        let byText = location - start <= end - location ? start : end
        guard textStorage?.editedMask.isEmpty ?? true,
              let layoutManager, let textContainer,
              let placed = placedImage(for: atom) else { return byText }
        let glyph = layoutManager.glyphRange(forCharacterRange: NSRange(location: location, length: 1), actualCharacterRange: nil)
        let x = layoutManager.boundingRect(forGlyphRange: glyph, in: textContainer).minX + textContainerInset.width
        return x < placed.rect.midX ? start : end
    }

    /// Where a click on an image that did not turn into a resize puts the
    /// caret: before the image for its left half, after it for its right.
    func caretLocation(forClickOn placed: PlacedImage, at point: NSPoint) -> Int {
        point.x < placed.rect.midX ? placed.markdownRange.location : NSMaxRange(placed.markdownRange)
    }

    /// Inserts `text` beside an image that has its line to itself, on a line
    /// of its own. Returns false, doing nothing, anywhere else.
    ///
    /// Text sharing a line with an image would sit at the foot of an
    /// image-tall line, and that line would go back to wrapping its hidden
    /// markdown into blank image-tall gaps (issue #10). So typing or pasting
    /// before an image opens a line above it, and after an image a line
    /// below it. Text that already brings its own line break (Return) is
    /// left to the normal path.
    @discardableResult
    func insertAtImageEdge(_ text: String) -> Bool {
        guard !text.isEmpty, !hasMarkedText() else { return false }
        let selection = selectedRange()
        guard selection.length == 0 else { return false }
        let ns = string as NSString
        let location = selection.location
        for atom in loadedImageReferences(touching: selection) where atom.isAloneInItem {
            if insertInImageItem(text, atom: atom, at: location) { return true }
        }
        for atom in loadedImageReferences(touching: selection) where atom.isAloneOnLine {
            let start = atom.markdownRange.location
            let end = NSMaxRange(atom.markdownRange)
            if location == start, !text.hasSuffix("\n"),
               ns.substring(with: NSRange(location: atom.lineRange.location, length: start - atom.lineRange.location))
                .trimmingCharacters(in: .whitespaces).isEmpty {
                replace(range: selection, with: text + "\n",
                        selecting: NSRange(location: start + (text as NSString).length, length: 0))
                return true
            }
            if location == end, !text.hasPrefix("\n"),
               ns.substring(with: NSRange(location: end, length: NSMaxRange(atom.lineRange) - end))
                .trimmingCharacters(in: .whitespaces).isEmpty {
                let insertion = "\n" + text
                replace(range: selection, with: insertion,
                        selecting: NSRange(location: end + (insertion as NSString).length, length: 0))
                return true
            }
        }
        return false
    }

    /// The list-item half of `insertAtImageEdge`: an item whose content is a
    /// picture keeps it that way. Typing after the picture starts the next
    /// item, the way Return there would; typing before it starts a new item
    /// above, unchecked, with the same marker.
    private func insertInImageItem(_ text: String, atom: LoadedImageReference, at location: Int) -> Bool {
        let ns = string as NSString
        let line = ns.substring(with: atom.lineRange)
        let start = atom.markdownRange.location
        let end = NSMaxRange(atom.markdownRange)
        if location == end, !text.hasPrefix("\n"),
           ns.substring(with: NSRange(location: end, length: NSMaxRange(atom.lineRange) - end))
            .trimmingCharacters(in: .whitespaces).isEmpty,
           let next = Self.nextItemInsertion(after: line) {
            let insertion = next + text
            replace(range: NSRange(location: location, length: 0), with: insertion,
                    selecting: NSRange(location: end + (insertion as NSString).length, length: 0))
            return true
        }
        if location == start, !text.hasSuffix("\n") {
            var marker = ns.substring(with: NSRange(location: atom.lineRange.location, length: start - atom.lineRange.location))
            if let item = Checklist.item(in: line) {
                marker = Checklist.emptyItem(indent: item.indent)
            }
            let insertion = marker + text + "\n"
            replace(range: NSRange(location: atom.lineRange.location, length: 0), with: insertion,
                    selecting: NSRange(location: atom.lineRange.location + ((marker + text) as NSString).length, length: 0))
            return true
        }
        return false
    }

    override func insertText(_ string: Any, replacementRange: NSRange) {
        if replacementRange.location == NSNotFound || replacementRange == selectedRange(),
           let text = (string as? String) ?? (string as? NSAttributedString)?.string,
           insertAtImageEdge(text) {
            return
        }
        super.insertText(string, replacementRange: replacementRange)
    }

    private func deletingWholeImages(_ command: () -> Void) {
        isInterceptingDeletion = true
        widenedDeletion = nil
        command()
        isInterceptingDeletion = false
        guard let widened = widenedDeletion else { return }
        widenedDeletion = nil
        replace(range: widened, with: "", selecting: NSRange(location: widened.location, length: 0))
    }

    override func shouldChangeText(inRanges affectedRanges: [NSValue], replacementStrings: [String]?) -> Bool {
        if isInterceptingDeletion,
           affectedRanges.count == 1,
           (replacementStrings ?? [""]).allSatisfy(\.isEmpty) {
            let range = affectedRanges[0].rangeValue
            let widened = rangeCoveringWholeImages(range)
            if widened != range {
                widenedDeletion = widened
                return false
            }
        }
        return super.shouldChangeText(inRanges: affectedRanges, replacementStrings: replacementStrings)
    }

    override func deleteBackward(_ sender: Any?) {
        if deleteBackwardBelowImage() { return }
        deletingWholeImages { super.deleteBackward(sender) }
    }

    /// Backspace at the start of the line under an image (one alone on its
    /// line, or the content of a list item). Joining would put that line's
    /// text at the foot of the image-tall line, so instead the first
    /// Backspace selects the image, drawn tinted, and a second deletes the
    /// image's line, moving the text up to where the image was; one undo
    /// brings it back. An empty line under the image is not handled here:
    /// the ordinary Backspace already deletes it and leaves the caret after
    /// the image. False means "Backspace as usual".
    private func deleteBackwardBelowImage() -> Bool {
        let selection = selectedRange()
        let ns = string as NSString

        if let pending = imageSelectedByBackspace, selection == pending, NSMaxRange(pending) <= ns.length {
            imageSelectedByBackspace = nil
            let line = ns.lineRange(for: pending)
            let endsInNewline = line.length > 0 && ns.character(at: NSMaxRange(line) - 1) == 0x0A
            if endsInNewline {
                replace(range: line, with: "", selecting: NSRange(location: line.location, length: 0))
            } else {
                let target = line.location > 0
                    ? NSRange(location: line.location - 1, length: line.length + 1)
                    : line
                replace(range: target, with: "", selecting: NSRange(location: target.location, length: 0))
            }
            return true
        }

        guard selection.length == 0, selection.location > 0, selection.location < ns.length,
              ns.character(at: selection.location - 1) == 0x0A,
              ns.character(at: selection.location) != 0x0A else { return false }
        let above = NSRange(location: selection.location - 1, length: 0)
        guard let atom = loadedImageReferences(touching: above).first(where: { atom in
            (atom.isAloneOnLine || atom.isAloneInItem)
                && ns.substring(with: NSRange(location: NSMaxRange(atom.markdownRange),
                                              length: selection.location - 1 - NSMaxRange(atom.markdownRange)))
                    .trimmingCharacters(in: .whitespaces).isEmpty
        }) else { return false }
        setSelectedRange(atom.markdownRange)
        imageSelectedByBackspace = atom.markdownRange
        return true
    }
    override func deleteForward(_ sender: Any?) { deletingWholeImages { super.deleteForward(sender) } }
    override func deleteWordBackward(_ sender: Any?) { deletingWholeImages { super.deleteWordBackward(sender) } }
    override func deleteWordForward(_ sender: Any?) { deletingWholeImages { super.deleteWordForward(sender) } }
    override func deleteToBeginningOfLine(_ sender: Any?) { deletingWholeImages { super.deleteToBeginningOfLine(sender) } }
    override func deleteToEndOfLine(_ sender: Any?) { deletingWholeImages { super.deleteToEndOfLine(sender) } }
    override func deleteToBeginningOfParagraph(_ sender: Any?) { deletingWholeImages { super.deleteToBeginningOfParagraph(sender) } }
    override func deleteToEndOfParagraph(_ sender: Any?) { deletingWholeImages { super.deleteToEndOfParagraph(sender) } }
    override func deleteBackwardByDecomposingPreviousCharacter(_ sender: Any?) {
        deletingWholeImages { super.deleteBackwardByDecomposingPreviousCharacter(sender) }
    }

    /// The image a press at `point` grabs: the picture itself, or the
    /// strip just past its right edge.
    func imageForResize(at point: NSPoint) -> PlacedImage? {
        placedImages().first { placed in
            var zone = placed.rect
            zone.size.width += Self.resizeHandleOverhang
            return zone.contains(point)
        }
    }

    /// Whether the pointer at `point` should say "resize". Set from
    /// `mouseMoved` and `cursorUpdate`, not cursor rects: NSTextView sets the
    /// I-beam itself on every cursor update, which overrode the old cursor
    /// rects, so the resize cursor never showed and nothing said an image
    /// could be dragged at all.
    func wantsResizeCursor(at point: NSPoint) -> Bool {
        imageForResize(at: point) != nil
    }

    /// The widest `placed` can be dragged: the rest of its line's column.
    func resizeRoom(for placed: PlacedImage) -> CGFloat {
        let column = imageColumnWidth
        guard column > 48, let textContainer else { return .greatestFiniteMagnitude }
        let columnRight = textContainerInset.width + textContainer.lineFragmentPadding + column
        return max(Self.minimumImageWidth, columnRight - placed.rect.minX - 1)
    }

    /// Drag an image left or right to resize it. The width lives in the text,
    /// so the result is still something you could have typed by hand.
    func beginResize(_ placed: PlacedImage, from startPoint: NSPoint) {
        let startWidth = placed.rect.width
        let room = resizeRoom(for: placed)
        resizingRange = placed.markdownRange
        previewWidth = startWidth
        var isDragging = false

        // A left-mouse-down is matched too, though one cannot arrive while
        // the button is held: if an up is ever lost, the next press ends this
        // loop and is handed back to the window, instead of the loop quietly
        // swallowing every drag that follows.
        window?.trackEvents(
            matching: [.leftMouseDragged, .leftMouseUp, .leftMouseDown],
            timeout: .infinity,
            mode: .default
        ) { event, stop in
            guard let event else {
                stop.pointee = true
                return
            }
            let point = self.convert(event.locationInWindow, from: nil)

            if event.type == .leftMouseDragged {
                isDragging = isDragging || Self.isResizeDrag(from: startPoint, to: point)
                guard isDragging else { return }
                self.previewWidth = Self.resizedWidth(from: startPoint.x, to: point.x, starting: startWidth, maximum: room)
                self.needsDisplay = true
                return
            }

            stop.pointee = true
            if event.type == .leftMouseDown {
                NSApp.postEvent(event, atStart: true)
            }
            defer {
                self.resizingRange = nil
                self.previewWidth = nil
                self.needsDisplay = true
            }
            guard isDragging, let finalWidth = self.previewWidth, abs(finalWidth - startWidth) > 1 else {
                // A click, not a drag: the image is one character, so the
                // caret goes before or after it by which half was clicked.
                self.window?.makeFirstResponder(self)
                self.setSelectedRange(NSRange(location: self.caretLocation(forClickOn: placed, at: startPoint), length: 0))
                return
            }

            let ns = self.string as NSString
            let markdown = ns.substring(with: placed.markdownRange)
            guard let rewritten = Attachments.settingWidth(
                finalWidth,
                on: markdown,
                at: NSRange(location: 0, length: (markdown as NSString).length)
            ) else { return }

            self.replace(range: placed.markdownRange, with: rewritten, selecting: nil)
        }
    }
}
