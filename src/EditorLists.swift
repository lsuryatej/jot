import AppKit
import Carbon.HIToolbox

/// List mode, and moving list items by keyboard or by dragging a marker.
extension ChecklistTextView {
    // MARK: - List mode

    var isListMode: Bool {
        // A code note is never also a list note: both keywords claim the whole
        // first line, and if someone configures the same word for both, the
        // code block wins. Rendering a note as plain monospaced text is the
        // more literal reading of "this line says code", and it is the mode
        // that switches everything else off, so letting it win keeps the two
        // from half-applying over each other.
        !isCodeMode && Checklist.isListMode(string, keyword: listKeyword)
    }

    /// Converts the body the moment the keyword appears, and only then.
    ///
    /// Done on the transition rather than continuously: converting on every
    /// keystroke would turn a half-typed word into an item under the cursor.
    func applyListModeIfNeeded() {
        let nowListMode = isListMode
        defer { wasListMode = nowListMode }
        guard nowListMode, !wasListMode else { return }

        let converted = Checklist.convertedToList(string, keyword: listKeyword)
        guard converted != string else { return }

        let caret = selectedRange()
        let whole = NSRange(location: 0, length: (string as NSString).length)
        // Deferred: the text storage is mid-edit when this is called.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let shift = (converted as NSString).length - whole.length
            self.replace(
                range: NSRange(location: 0, length: (self.string as NSString).length),
                with: converted,
                selecting: NSRange(location: max(0, caret.location + max(0, shift)), length: 0)
            )
        }
    }

    // MARK: - Moving list items

    /// Ctrl-Cmd-Up/Down. True when the chord was the list's: the item moved,
    /// or it was already at the end of its list and the move beeped. False
    /// when the caret is not in a list item, so the chord can mean Move Note.
    @discardableResult
    func moveListItem(_ direction: ListMove.Direction) -> Bool {
        guard !isCodeMode else { return false }
        switch ListMove.move(direction, in: string, selection: selectedRange()) {
        case .notInList:
            return false
        case .atBoundary:
            beep()
            return true
        case .moved(let edit):
            applyListMove(edit)
            // Only scrolls when the item left the visible area; a move inside
            // it leaves the view exactly where it was.
            scrollRangeToVisible(selectedRange())
            return true
        }
    }

    /// One `replace`, so one undo step, with coalescing broken first so it
    /// never merges into the typing before it.
    private func applyListMove(_ edit: ListMove.Edit) {
        breakUndoCoalescing()
        replace(range: edit.range, with: edit.replacement, selecting: edit.selection)
        undoManager?.setActionName("Move Item")
        let edited = NSRange(location: edit.range.location, length: (edit.replacement as NSString).length)
        applyLinkFolding(in: (string as NSString).lineRange(for: edited))
    }

    /// A press on a list item's marker.
    struct ListMarkerHit: Equatable {
        /// Where the item's line starts.
        var lineLocation: Int
        /// A checkbox toggles on a plain click; a bullet or number places
        /// the caret.
        var isCheckbox: Bool
    }

    /// The list marker under `point` (checkbox, bullet or number), if any.
    /// The marker's own glyphs plus a few points either side, on its line.
    func listMarkerHit(at point: NSPoint) -> ListMarkerHit? {
        guard !isCodeMode, let layoutManager, let textContainer else { return nil }
        let ns = string as NSString
        guard ns.length > 0 else { return nil }
        let lineRange = contentRange(forLineAt: characterIndexForInsertion(at: point))
        let line = ns.substring(with: lineRange)

        let marker: NSRange
        let isCheckbox: Bool
        if let item = Checklist.item(in: line) {
            (marker, isCheckbox) = (item.markerRange, true)
        } else if let item = OrderedList.item(in: line) {
            (marker, isCheckbox) = (item.markerRange, false)
        } else if let item = Bullet.item(in: line) {
            (marker, isCheckbox) = (item.markerRange, false)
        } else {
            return nil
        }

        let absolute = NSRange(location: lineRange.location + marker.location, length: marker.length)
        let glyphs = layoutManager.glyphRange(forCharacterRange: absolute, actualCharacterRange: nil)
        guard glyphs.length > 0 else { return nil }
        let rect = layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer)
            .offsetBy(dx: textContainerInset.width, dy: textContainerInset.height)
        let fragment = layoutManager.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil)
            .offsetBy(dx: textContainerInset.width, dy: textContainerInset.height)
        guard point.x >= rect.minX - 4, point.x <= rect.maxX + 4,
              point.y >= fragment.minY, point.y <= fragment.maxY
        else { return nil }
        return ListMarkerHit(lineLocation: lineRange.location, isCheckbox: isCheckbox)
    }

    /// Pointing hand over a checkbox (it is a button first, and draggable),
    /// open hand over a bullet or number (draggable only).
    func listMarkerCursor(at point: NSPoint, modifiers: NSEvent.ModifierFlags) -> NSCursor? {
        guard modifiers.shortcutModifiers.isEmpty, let hit = listMarkerHit(at: point) else { return nil }
        return hit.isCheckbox ? .pointingHand : .openHand
    }

    /// How far the pointer travels before a press on a marker is a drag. A
    /// hand never releases exactly where it pressed, and a click on a
    /// checkbox must toggle it, not nudge the item.
    static let listDragThreshold: CGFloat = 4

    static func isListDrag(from start: NSPoint, to point: NSPoint) -> Bool {
        hypot(point.x - start.x, point.y - start.y) >= listDragThreshold
    }

    /// The slot whose line is nearest `y`.
    static func nearestSlot(toY y: CGFloat, slotYs: [CGFloat]) -> Int {
        slotYs.indices.min(by: { abs(slotYs[$0] - y) < abs(slotYs[$1] - y) }) ?? 0
    }

    /// The y of each drop slot in view coordinates: the top of each
    /// sibling's first line, then the foot of the last sibling's last line.
    func listDropSlotYs(for context: ListMove.DragContext) -> [CGFloat] {
        guard let layoutManager, let textContainer else { return [] }
        layoutManager.ensureLayout(for: textContainer)
        func fragment(at location: Int) -> NSRect {
            let glyph = layoutManager.glyphIndexForCharacter(at: location)
            return layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                .offsetBy(dx: textContainerInset.width, dy: textContainerInset.height)
        }
        var ys = context.itemRanges.map { fragment(at: $0.location).minY }
        if let last = context.itemRanges.last {
            ys.append(fragment(at: max(last.location, NSMaxRange(last) - 1)).maxY)
        }
        return ys
    }

    /// A press on a marker that never became a drag.
    func finishListMarkerClick(_ hit: ListMarkerHit, at point: NSPoint) {
        let ns = string as NSString
        guard hit.lineLocation <= ns.length else { return }
        if hit.isCheckbox {
            let lineRange = contentRange(forLineAt: hit.lineLocation)
            let line = ns.substring(with: lineRange)
            replace(range: lineRange, with: Checklist.toggled(block: line), selecting: selectedRange())
        } else {
            window?.makeFirstResponder(self)
            setSelectedRange(NSRange(location: characterIndexForInsertion(at: point), length: 0))
        }
    }

    /// Drops the item on the line starting at `lineLocation` into `slot`.
    /// False when the drop changes nothing.
    @discardableResult
    func dropListItem(lineLocation: Int, toSlot slot: Int) -> Bool {
        guard let edit = ListMove.move(in: string, itemAt: lineLocation, toSlot: slot, selection: selectedRange()) else {
            return false
        }
        applyListMove(edit)
        return true
    }

    private static let dropIndicatorHeight: CGFloat = 6

    private func dropIndicatorRect(atY y: CGFloat, context: ListMove.DragContext) -> NSRect {
        guard let layoutManager, let textContainer, let first = context.itemRanges.first else { return .zero }
        let indentEnd = (string as NSString).substring(with: first).prefix { $0 == " " || $0 == "\t" }.utf16.count
        let markerGlyph = layoutManager.glyphIndexForCharacter(at: first.location + indentEnd)
        let markerX = layoutManager.boundingRect(forGlyphRange: NSRange(location: markerGlyph, length: 1), in: textContainer).minX
        let left = textContainerInset.width + markerX - Self.dropIndicatorHeight / 2
        let right = textContainerInset.width + textContainer.size.width - textContainer.lineFragmentPadding
        let height = Self.dropIndicatorHeight
        return NSRect(x: left, y: y - height / 2, width: max(height, right - left), height: height)
    }

    /// The standard Mac insertion mark: a small ring where the item will
    /// land, and a line running out from it.
    func drawListDropIndicator(_ rect: NSRect) {
        ink.accent.set()
        let ring = NSBezierPath(ovalIn: NSRect(x: rect.minX, y: rect.minY, width: rect.height, height: rect.height).insetBy(dx: 1, dy: 1))
        ring.lineWidth = 1.5
        ring.stroke()
        NSBezierPath(
            roundedRect: NSRect(x: rect.minX + rect.height - 1, y: rect.midY - 1, width: rect.width - rect.height + 1, height: 2),
            xRadius: 1, yRadius: 1
        ).fill()
    }

    /// Follows a press on a marker until release: a click if it stayed put,
    /// a reorder if it travelled. Escape cancels a drag.
    func trackListMarker(_ hit: ListMarkerHit, from start: NSPoint) {
        let context = ListMove.dragContext(in: string, itemAt: hit.lineLocation)
        var travelled = false
        var isDragging = false
        var slot: Int?

        func endDrag() {
            if isDragging { NSCursor.pop() }
            listDropIndicator = nil
        }

        // As in `beginResize`: a stray left-mouse-down ends the loop and is
        // handed back, so a lost mouse-up can never strand it.
        window?.trackEvents(
            matching: [.leftMouseDragged, .leftMouseUp, .leftMouseDown, .keyDown],
            timeout: .infinity,
            mode: .default
        ) { event, stop in
            guard let event else {
                endDrag()
                stop.pointee = true
                return
            }
            switch event.type {
            case .leftMouseDragged:
                let point = self.convert(event.locationInWindow, from: nil)
                travelled = travelled || Self.isListDrag(from: start, to: point)
                guard travelled, let context, context.itemRanges.count > 1 else { return }
                if !isDragging {
                    isDragging = true
                    NSCursor.closedHand.push()
                }
                self.autoscroll(with: event)
                // Recomputed after the autoscroll, which may have moved the
                // view under a pointer that stayed still.
                let current = self.convert(event.locationInWindow, from: nil)
                let ys = self.listDropSlotYs(for: context)
                guard !ys.isEmpty else { return }
                let nearest = Self.nearestSlot(toY: current.y, slotYs: ys)
                slot = nearest
                self.listDropIndicator = context.isNoOp(slot: nearest)
                    ? nil
                    : self.dropIndicatorRect(atY: ys[nearest], context: context)
            case .keyDown:
                guard event.keyCode == UInt16(kVK_Escape) else { return }
                endDrag()
                stop.pointee = true
            default:
                stop.pointee = true
                if event.type == .leftMouseDown {
                    NSApp.postEvent(event, atStart: true)
                }
                let wasDragging = isDragging
                endDrag()
                guard event.type == .leftMouseUp else { return }
                if wasDragging {
                    if let slot { self.dropListItem(lineLocation: hit.lineLocation, toSlot: slot) }
                } else if !travelled {
                    self.finishListMarkerClick(hit, at: start)
                }
            }
        }
    }
}
