import AppKit

/// Clicks, and which cursor shows over what.
extension ChecklistTextView {
    // MARK: - Clicking the box

    override func mouseDown(with event: NSEvent) {
        // The rest of a double-click on a result would select a word in the
        // line beside it.
        if event.clickCount > 1, event.modifierFlags.shortcutModifiers.isEmpty,
           mathResult(at: convert(event.locationInWindow, from: nil)) != nil {
            return
        }
        guard event.clickCount == 1, (string as NSString).length > 0 else {
            super.mouseDown(with: event)
            return
        }

        let point = convert(event.locationInWindow, from: nil)
        // A press on a list marker might be a click (toggle the box, place
        // the caret) or the start of a drag to reorder; only movement past
        // the threshold tells them apart. Any modifier keeps the ordinary
        // meaning (Shift extends a selection, Cmd opens a link).
        if event.modifierFlags.shortcutModifiers.isEmpty, imageForResize(at: point) == nil,
           let hit = listMarkerHit(at: point) {
            trackListMarker(hit, from: point)
            return
        }
        guard handleSpecialClick(at: point, modifiers: event.modifierFlags) else {
            isTrackingClick = true
            defer { isTrackingClick = false }
            super.mouseDown(with: event)
            return
        }
    }

    /// The actual hit-test-and-act logic, isolated from window-coordinate
    /// conversion so it is directly testable: `point` must already be in this
    /// view's own coordinate space. Returns true when the click was claimed
    /// (a checkbox toggled, or an image resize began) and false when the
    /// caller should fall through to normal caret placement.
    ///
    /// Kept separate from `mouseDown` itself for a second reason beyond
    /// testability: constructing a real `NSWindow` to drive `mouseDown`
    /// through `convert(_:from:)` hangs indefinitely in a plain command-line
    /// process with no window server session, which this project's
    /// swiftc-only test binary is. Testing this method directly sidesteps
    /// that entirely, rather than fighting it.
    ///
    /// `modifiers` comes from the click event itself rather than the live
    /// `NSEvent.modifierFlags`, so a test can say whether Cmd was down, and
    /// `pasteboard` is a parameter so it need not touch the real clipboard.
    @discardableResult
    func handleSpecialClick(
        at point: NSPoint, modifiers: NSEvent.ModifierFlags = [], pasteboard: NSPasteboard = .general
    ) -> Bool {
        if let placed = imageForResize(at: point) {
            beginResize(placed, from: point)
            return true
        }

        // A currency hint says the sum was skipped because of a setting, so
        // clicking it goes to the setting rather than placing a caret in the
        // margin, where there is no text to edit anyway. Clicking an answer
        // copies it; Shift+click still extends the selection.
        if let result = mathResult(at: point) {
            if result.isHint {
                NotificationCenter.default.post(name: .jotRequestPrivacySettings, object: nil)
                return true
            }
            if modifiers.shortcutModifiers.isEmpty {
                copyMathResult(result.text, onLineAt: result.lineRange.location, to: pasteboard)
                return true
            }
        }

        // Cmd+click opens, the Zed / VS Code convention. Any link counts, not
        // only the long ones that get shrunk. A Cmd+click anywhere else falls
        // through to NSTextView's own Cmd+click (discontiguous selection).
        if modifiers.contains(.command), let url = openableLink(at: point) {
            if LinkShrink.isSafeToOpen(url) {
                linkOpener(url)
            } else {
                NSSound.beep()
            }
            return true
        }

        // A plain click on a collapsed link opens it up for editing. Claimed
        // rather than passed on, because unfolding moves the text under the
        // pointer: the caret goes on the character that was clicked, placed
        // here before the layout shifts, not whatever ends up under the
        // pointer afterwards.
        if !modifiers.contains(.command), let match = linkMatch(at: point), !isExpanded(match) {
            let index = min(
                max(characterIndexForInsertion(at: point), match.displayRange.location),
                NSMaxRange(match.displayRange)
            )
            window?.makeFirstResponder(self)
            setSelectedRange(NSRange(location: index, length: 0))
            revealsLinkAtSelection = true
            applyLinkFolding(in: match.range)
            return true
        }

        let index = characterIndexForInsertion(at: point)
        let lineRange = contentRange(forLineAt: index)
        let line = parsedText.substring(with: lineRange)

        guard let item = Checklist.item(in: line) else { return false }

        let markerStart = lineRange.location + item.markerRange.location
        let markerEnd = markerStart + item.markerRange.length
        guard index >= markerStart, index <= markerEnd else { return false }

        let updated = Checklist.toggled(block: line)
        replace(range: lineRange, with: updated, selecting: selectedRange())
        return true
    }

    override func cursorUpdate(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if wantsResizeCursor(at: point) {
            NSCursor.resizeLeftRight.set()
            showsResizeCursor = true
            return
        }
        if let cursor = listMarkerCursor(at: point, modifiers: event.modifierFlags) {
            cursor.set()
            showsMarkerCursor = true
            return
        }
        if wantsHandCursor(at: point, modifiers: event.modifierFlags) {
            NSCursor.pointingHand.set()
            showsLinkCursor = true
            return
        }
        super.cursorUpdate(with: event)
    }

    /// Over a link that Cmd+click would open, or a math result that a click
    /// would copy.
    func wantsHandCursor(at point: NSPoint, modifiers: NSEvent.ModifierFlags) -> Bool {
        if wantsLinkCursor(at: point, modifiers: modifiers) { return true }
        guard let result = mathResult(at: point) else { return false }
        return result.isHint || modifiers.shortcutModifiers.isEmpty
    }

    /// NSTextView's own tracking only reports what it needs for the I-beam,
    /// so this view asks for mouse-moved events of its own.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let linkCursorTrackingArea { removeTrackingArea(linkCursorTrackingArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        linkCursorTrackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        updateLinkCursor(at: convert(event.locationInWindow, from: nil), modifiers: event.modifierFlags)
    }

    /// Pressing or releasing Cmd with the pointer already resting on a link
    /// changes the cursor without waiting for the mouse to move.
    override func flagsChanged(with event: NSEvent) {
        super.flagsChanged(with: event)
        guard let window else { return }
        let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        updateLinkCursor(at: point, modifiers: event.modifierFlags)
    }

    /// Leaving the view drops the hand at once rather than leaving it
    /// stuck on whatever the pointer moves over next.
    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        if showsLinkCursor || showsResizeCursor || showsMarkerCursor {
            NSCursor.arrow.set()
            showsLinkCursor = false
            showsResizeCursor = false
            showsMarkerCursor = false
        }
    }

    private func updateLinkCursor(at point: NSPoint, modifiers: NSEvent.ModifierFlags) {
        if wantsHandCursor(at: point, modifiers: modifiers) {
            NSCursor.pointingHand.set()
            showsLinkCursor = true
            showsResizeCursor = false
        } else if wantsResizeCursor(at: point) {
            NSCursor.resizeLeftRight.set()
            showsResizeCursor = true
            showsLinkCursor = false
            showsMarkerCursor = false
        } else if let cursor = listMarkerCursor(at: point, modifiers: modifiers) {
            cursor.set()
            showsMarkerCursor = true
            showsLinkCursor = false
            showsResizeCursor = false
        } else if showsLinkCursor || showsResizeCursor || showsMarkerCursor {
            NSCursor.iBeam.set()
            showsLinkCursor = false
            showsResizeCursor = false
            showsMarkerCursor = false
        }
    }
}
