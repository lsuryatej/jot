import AppKit
import Carbon.HIToolbox
import Foundation

// Real ChecklistTextView instances, exercised directly — no XCTest, no Xcode
// project, no running NSApplication. Layout, geometry, and event dispatch all
// work headlessly; only actual window-server interaction (real clicks, real
// screen rendering) is out of reach here, and none of what's tested needs it.
//
// This exists because every bug found by hand this project — font growth,
// caret position, paste dispatch, checklist click precision — lived in this
// exact layer, which until now had zero automated coverage. Pure-logic tests
// elsewhere could not have caught any of them.

func makeTextView(_ text: String = "") -> ChecklistTextView {
    // Deliberately never attached to a real NSWindow: constructing one hangs
    // indefinitely in a plain command-line process with no window server
    // session, which this swiftc-only test binary is. handleSpecialClick(at:)
    // exists specifically so click behaviour is testable without one.
    let view = ChecklistTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 400))
    view.baseFont = .monospacedSystemFont(ofSize: 13, weight: .regular)
    view.textStorage?.delegate = view
    view.string = text
    view.applyChecklistStyling()
    return view
}

/// The on-screen rect of a character range, in the text view's own coordinate
/// space — the same transform `mouseDown` and the math/image renderers use
/// internally (glyph rect + textContainerInset).
private func viewRect(for range: NSRange, in view: ChecklistTextView) -> NSRect? {
    guard let lm = view.layoutManager, let tc = view.textContainer else { return nil }
    lm.ensureLayout(for: tc)
    var rect = lm.boundingRect(forGlyphRange: lm.glyphRange(forCharacterRange: range, actualCharacterRange: nil), in: tc)
    rect.origin.x += view.textContainerInset.width
    rect.origin.y += view.textContainerInset.height
    return rect
}

/// `point` is in the text view's own (flipped) coordinate space, matching
/// `viewRect(for:in:)`. Calls the coordinate-independent hit-test method
/// directly rather than routing a synthesized event through the real
/// `mouseDown`, since that requires a real window (see `makeTextView`).
private func click(at point: NSPoint, on view: ChecklistTextView) {
    view.handleSpecialClick(at: point)
}

private func keyEquivalent(_ view: ChecklistTextView, chars: String, modifiers: NSEvent.ModifierFlags) -> Bool {
    let event = NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
        windowNumber: 0, context: nil, characters: chars, charactersIgnoringModifiers: chars,
        isARepeat: false, keyCode: 0
    )!
    return view.performKeyEquivalent(with: event)
}

/// Like `keyEquivalent`, but with a real `keyCode` — the arrow-key shortcuts
/// (note switching, note reordering) dispatch on `event.keyCode` rather than
/// `charactersIgnoringModifiers`, since arrow keys carry no ordinary
/// character.
private func arrowKeyEquivalent(_ view: ChecklistTextView, keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
    let event = NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
        windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
        isARepeat: false, keyCode: keyCode
    )!
    return view.performKeyEquivalent(with: event)
}

func runUILayerTests() {

    // MARK: - Cmd+L dispatch (the bug class: paste/shortcut dispatch)

    suite("Cmd+L toggles the checklist via performKeyEquivalent") {
        let view = makeTextView("- [ ] task")
        view.setSelectedRange(NSRange(location: 3, length: 0))
        let handled = keyEquivalent(view, chars: "l", modifiers: .command)
        check(handled, "Cmd+L reports itself as handled, so AppKit does not also beep or insert 'l'")
        equal(view.string, "- [x] task", "the line actually toggled")
    }

    suite("Cmd+L with no command modifier does nothing") {
        let view = makeTextView("- [ ] task")
        let handled = keyEquivalent(view, chars: "l", modifiers: [])
        check(!handled, "plain 'l' is not a shortcut and must fall through to normal typing")
        equal(view.string, "- [ ] task", "text unchanged")
    }

    suite("Cmd+N posts the new-note notification rather than inserting 'n'") {
        let view = makeTextView("existing")
        var fired = false
        let token = NotificationCenter.default.addObserver(forName: .jotRequestNewNote, object: nil, queue: nil) { _ in
            fired = true
        }
        defer { NotificationCenter.default.removeObserver(token) }

        let handled = keyEquivalent(view, chars: "n", modifiers: .command)
        check(handled, "Cmd+N reports itself as handled")
        check(fired, "the notification actually posted")
        equal(view.string, "existing", "text is untouched — 'n' must never land in the note")
    }

    // MARK: - Header buttons (the bug class: NSApp.sendAction's responder
    // chain silently landing on the wrong thing, or nothing)
    //
    // The header's Checklist/Highlight buttons used to route through
    // NSApp.sendAction(_:to: nil, from: nil), which walks the key window's
    // responder chain to find something that implements the selector. A
    // real, reported bug (a rapid second click on Highlight corrupting text
    // instead of unwrapping it) traced back to that indirection rather than
    // the toggle logic itself, which round-trips cleanly under direct,
    // repeated calls (see HighlightTests.swift). The fix has the button
    // post a notification and the view observe it directly instead — these
    // two tests cover that actual mechanism, not just the toggle logic it
    // now reaches.

    suite("the header's Checklist button reaches the view via notification, not the responder chain") {
        let view = makeTextView("- [ ] task")
        view.enableHeaderToggleButtons()
        view.setSelectedRange(NSRange(location: 3, length: 0))

        NotificationCenter.default.post(name: .jotRequestToggleChecklistFromHeader, object: nil)
        equal(view.string, "- [x] task", "the notification reached this exact view and applied the toggle")

        NotificationCenter.default.removeObserver(view)
    }

    suite("the header's Highlight button reaches the view via notification, not the responder chain") {
        let view = makeTextView("remember this")
        view.enableHeaderToggleButtons()
        view.setSelectedRange(NSRange(location: 9, length: 4))  // "this"

        NotificationCenter.default.post(name: .jotRequestToggleHighlightFromHeader, object: nil)
        equal(view.string, "remember ==this==", "the notification reached this exact view and applied the toggle")

        NotificationCenter.default.removeObserver(view)
    }

    suite("a view that never opted in does not react to the header notifications") {
        // enableHeaderToggleButtons() is only ever called for the single-note
        // editor; a view that never called it (standing in for Screen Edge
        // mode's cards, which have no such buttons) must ignore these.
        let view = makeTextView("- [ ] task")
        view.setSelectedRange(NSRange(location: 3, length: 0))

        NotificationCenter.default.post(name: .jotRequestToggleChecklistFromHeader, object: nil)
        equal(view.string, "- [ ] task", "untouched — this view was never registered as an observer")
    }

    suite("Cmd-Option-Right posts the next-note notification") {
        let view = makeTextView("existing")
        var fired = false
        let token = NotificationCenter.default.addObserver(forName: .jotRequestNextNote, object: nil, queue: nil) { _ in
            fired = true
        }
        defer { NotificationCenter.default.removeObserver(token) }

        let handled = arrowKeyEquivalent(view, keyCode: UInt16(kVK_RightArrow), modifiers: [.command, .option])
        check(handled, "Cmd-Option-Right reports itself as handled")
        check(fired, "the next-note notification actually posted")
    }

    suite("Cmd-Option-Left posts the previous-note notification") {
        let view = makeTextView("existing")
        var fired = false
        let token = NotificationCenter.default.addObserver(forName: .jotRequestPreviousNote, object: nil, queue: nil) { _ in
            fired = true
        }
        defer { NotificationCenter.default.removeObserver(token) }

        let handled = arrowKeyEquivalent(view, keyCode: UInt16(kVK_LeftArrow), modifiers: [.command, .option])
        check(handled, "Cmd-Option-Left reports itself as handled")
        check(fired, "the previous-note notification actually posted")
    }

    suite("Option-Cmd-Up/Down move the note, beside Option-Cmd-Left/Right") {
        let view = makeTextView("existing")
        var up = 0, down = 0
        let upToken = NotificationCenter.default.addObserver(forName: .jotRequestMoveNoteUp, object: nil, queue: nil) { _ in up += 1 }
        let downToken = NotificationCenter.default.addObserver(forName: .jotRequestMoveNoteDown, object: nil, queue: nil) { _ in down += 1 }
        defer {
            NotificationCenter.default.removeObserver(upToken)
            NotificationCenter.default.removeObserver(downToken)
        }

        check(arrowKeyEquivalent(view, keyCode: UInt16(kVK_UpArrow), modifiers: [.command, .option]),
              "Option-Cmd-Up is claimed")
        check(arrowKeyEquivalent(view, keyCode: UInt16(kVK_DownArrow), modifiers: [.command, .option]),
              "Option-Cmd-Down is claimed")
        equal(up, 1, "Option-Cmd-Up posted move-up once")
        equal(down, 1, "Option-Cmd-Down posted move-down once")

        // Ctrl-Cmd-Up/Down belong to list items now, as in Apple Notes.
        _ = arrowKeyEquivalent(view, keyCode: UInt16(kVK_UpArrow), modifiers: [.command, .control])
        _ = arrowKeyEquivalent(view, keyCode: UInt16(kVK_DownArrow), modifiers: [.command, .control])
        equal(up, 1, "Ctrl-Cmd-Up no longer moves the note")
        equal(down, 1, "Ctrl-Cmd-Down no longer moves the note")
    }

    suite("Shift-Cmd-Delete asks to delete this editor's note; Cmd-Delete stays a text edit") {
        let view = makeTextView("existing")
        let id = UUID()
        view.noteID = id
        var requests: [UUID?] = []
        let token = NotificationCenter.default.addObserver(forName: .jotRequestDeleteNote, object: nil, queue: nil) { note in
            requests.append(note.object as? UUID)
        }
        defer { NotificationCenter.default.removeObserver(token) }

        check(arrowKeyEquivalent(view, keyCode: UInt16(kVK_Delete), modifiers: [.command, .shift]),
              "Shift-Cmd-Delete is claimed")
        equal(requests, [id], "naming the note this editor shows, so a Screen Edge card deletes itself")

        // Cmd-Delete is NSTextView's delete-to-start-of-line. Claiming it
        // here, or giving it to a menu item (menus see key equivalents before
        // the text view's key bindings), would delete the note instead.
        check(!arrowKeyEquivalent(view, keyCode: UInt16(kVK_Delete), modifiers: [.command]),
              "Cmd-Delete falls through to the text view")
        equal(requests.count, 1, "and asks for nothing")
    }

    suite("plain Right arrow (no modifiers) is not the note-switch shortcut") {
        let view = makeTextView("existing")
        let handled = arrowKeyEquivalent(view, keyCode: UInt16(kVK_RightArrow), modifiers: [])
        check(!handled, "an ordinary arrow key must fall through to normal caret movement")
    }

    suite("Shift-Cmd-V is claimed even with nothing on the clipboard") {
        // Regression guard for a shortcut silently falling through to normal
        // paste when there is no image to extract text from.
        let view = makeTextView("existing")
        let handled = keyEquivalent(view, chars: "V", modifiers: [.command, .shift])
        check(handled, "the app's own shortcut claims the event rather than falling through")
    }

    // MARK: - Checkbox click precision (the bug class: click misses the box)

    suite("clicking the checkbox toggles it") {
        let view = makeTextView("- [ ] buy milk")
        guard let item = Checklist.item(in: view.string) else {
            check(false, "fixture note should parse as a checklist item")
            return
        }
        let markerRect = viewRect(for: item.markerRange, in: view)!
        let center = NSPoint(x: markerRect.midX, y: markerRect.midY)

        click(at: center, on: view)
        equal(view.string, "- [x] buy milk", "click on the box toggled it")
    }

    suite("clicking the checkbox again unchecks it") {
        let view = makeTextView("- [x] buy milk")
        let item = Checklist.item(in: view.string)!
        let markerRect = viewRect(for: item.markerRange, in: view)!
        click(at: NSPoint(x: markerRect.midX, y: markerRect.midY), on: view)
        equal(view.string, "- [ ] buy milk", "toggled back")
    }

    suite("clicking body text on a checklist line does not toggle it") {
        let view = makeTextView("- [ ] buy milk")
        let ns = view.string as NSString
        let bodyRange = NSRange(location: ns.length - 2, length: 1) // inside "milk"
        let bodyRect = viewRect(for: bodyRange, in: view)!
        click(at: NSPoint(x: bodyRect.midX, y: bodyRect.midY), on: view)
        equal(view.string, "- [ ] buy milk", "clicking the text, not the box, just places the caret")
    }

    suite("clicking a plain line with no checkbox does not crash or mutate it") {
        let view = makeTextView("just a note, no checklist here")
        click(at: NSPoint(x: 20, y: 7), on: view)
        equal(view.string, "just a note, no checklist here", "unchanged")
    }

    // MARK: - Caret geometry (the bug class: caret drawn like a superscript)

    suite("caret rect is anchored to text height, not the full line box") {
        let view = makeTextView("hello")
        // A line box much taller than the text — the exact shape of the bug:
        // extra leading is not distributed evenly, so centering in the box
        // floated the caret above the glyphs instead of sitting on them.
        let tallLineBox = NSRect(x: 5, y: 0, width: 2, height: 40)
        let caret = view.caretRect(from: tallLineBox)

        let expectedHeight = ceil(view.baseFont.ascender - view.baseFont.descender)
        equal(caret.height, expectedHeight, "caret height matches the text, not the 40pt box")
        check(caret.height < tallLineBox.height, "caret is shorter than an inflated line box")
    }

    suite("caret rect passes through unchanged when the box is already text-sized") {
        let view = makeTextView("hi")
        let textHeight = ceil(view.baseFont.ascender - view.baseFont.descender)
        let normalBox = NSRect(x: 0, y: 0, width: 2, height: textHeight)
        let caret = view.caretRect(from: normalBox)
        equal(caret, normalBox, "no adjustment needed when the box is already the right size")
    }

    // MARK: - Image click hit-testing (the bug class: images not rendered/found where expected)

    suite("an image reference is found by placedImages at a real screen rect") {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("jot-ui-img-\(UUID().uuidString)")
        let attachDir = dir.appendingPathComponent("Attachments")
        try? FileManager.default.createDirectory(at: attachDir, withIntermediateDirectories: true)
        // A tiny real PNG (1x1), since NSImage needs to actually decode it.
        let onePixelPNG = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
        try? onePixelPNG.write(to: attachDir.appendingPathComponent("a.png"))

        setenv("JOT_NOTES_FILE", dir.appendingPathComponent("notes.json").path, 1)
        defer { unsetenv("JOT_NOTES_FILE") }

        let view = makeTextView("before\n![120](Attachments/a.png)\nafter")
        view.layoutSubtreeIfNeeded()
        let placed = view.placedImages()

        equal(placed.count, 1, "exactly one image reference found")
        if let first = placed.first {
            check(first.rect.width > 0 && first.rect.height > 0, "the placed rect has real, positive size")
        }
    }

    suite("no image references means an empty placement list, not a crash") {
        let view = makeTextView("nothing but text here")
        equal(view.placedImages().count, 0, "no images, no placements")
    }

    // MARK: - Link folding (the bug class: hidden text still reserving its width)

    suite("a long link is folded down to just its domain") {
        let url = "https://www.example.com/some/very/long/path?query=1"
        let view = makeTextView("check this: \(url) thanks")
        view.recomputeLinkMatches()
        view.applyLinkFolding()

        guard let match = LinkShrink.matches(in: view.string).first, let lm = view.layoutManager else {
            check(false, "fixture note should contain one detected link")
            return
        }

        // One query covering the whole match, not two separate calls for its
        // scheme and domain sub-ranges: back-to-back glyphRange(forCharacterRange:)
        // calls on adjacent sub-ranges hand back a corrupted character-to-glyph
        // mapping on this SDK, even though the underlying fold is correct — a
        // single query across the same span reads back fine, and it's the same
        // one-query-per-match pattern `linkMatch(at:)` already uses in production.
        let wholeGlyphs = lm.glyphRange(forCharacterRange: match.range, actualCharacterRange: nil)
        check(wholeGlyphs.length > 0, "glyphs exist for the whole match")

        let matchStart = match.range.location
        let matchEnd = matchStart + match.range.length
        let displayStart = match.displayRange.location
        let displayEnd = displayStart + match.displayRange.length
        var everyHiddenCharIsHidden = true
        var everyShownCharIsShown = true
        var sawAHiddenChar = false

        for glyphIndex in wholeGlyphs.location..<(wholeGlyphs.location + wholeGlyphs.length) {
            let charIndex = lm.characterIndexForGlyph(at: glyphIndex)
            // The requested glyph range can extend a glyph past either
            // boundary of the character range that was asked for — a real
            // NSLayoutManager quirk, not part of what this test is checking.
            // Anything outside the match itself was never ours to fold.
            guard charIndex >= matchStart, charIndex < matchEnd else { continue }
            let isHidden = lm.notShownAttribute(forGlyphAt: glyphIndex)
            if charIndex >= displayStart, charIndex < displayEnd {
                if isHidden { everyShownCharIsShown = false }
            } else {
                sawAHiddenChar = true
                if !isHidden { everyHiddenCharIsHidden = false }
            }
        }

        check(sawAHiddenChar, "there is a scheme prefix to hide")
        check(everyHiddenCharIsHidden, "the scheme and path are actually removed from layout, not just colored invisible")
        check(everyShownCharIsShown, "the domain itself stays visible")
    }

    suite("a short link is left alone") {
        let view = makeTextView("see http://a.co for details")
        view.recomputeLinkMatches()
        view.applyLinkFolding()
        equal(LinkShrink.matches(in: view.string).count, 0, "nothing worth collapsing")
    }

    suite("a plain click on a collapsed link's domain expands it without editing the text") {
        let url = "https://www.example.com/some/very/long/path?query=1"
        let view = makeTextView(url)
        view.recomputeLinkMatches()
        view.applyLinkFolding()
        view.linkOpener = { _ in check(false, "a plain click must never open the link") }

        guard let match = LinkShrink.matches(in: view.string).first,
              let domainRect = viewRect(for: match.displayRange, in: view)
        else {
            check(false, "fixture note should contain one detected link")
            return
        }
        click(at: NSPoint(x: domainRect.midX, y: domainRect.midY), on: view)
        equal(view.string, url, "the click changes presentation only, never the text")
        check(view.isExpanded(match), "since issue #12, a plain click expands (Cmd+click opens)")
    }

    suite("expanding a link and collapsing it again round-trips the hidden glyphs") {
        let url = "https://www.example.com/some/very/long/path?query=1"
        let view = makeTextView(url + " end")
        view.recomputeLinkMatches()
        view.applyLinkFolding()

        guard let match = LinkShrink.matches(in: view.string).first,
              let domainRect = viewRect(for: match.displayRange, in: view),
              let lm = view.layoutManager
        else {
            check(false, "fixture note should contain one detected link")
            return
        }

        let hit = view.linkMatch(at: NSPoint(x: domainRect.midX, y: domainRect.midY))
        check(hit?.range.location == match.range.location, "the collapsed domain's own rect is what's hit-testable while folded")

        // Clicking into it expands it (issue #12; this used to be Cmd+click).
        click(at: NSPoint(x: domainRect.midX, y: domainRect.midY), on: view)
        let wholeGlyphs = lm.glyphRange(forCharacterRange: match.range, actualCharacterRange: nil)
        check(
            (0..<wholeGlyphs.length).allSatisfy { !lm.notShownAttribute(forGlyphAt: wholeGlyphs.location + $0) },
            "expanded — every glyph in the URL is visible again"
        )

        // Moving the caret off the link folds it again.
        view.setSelectedRange(NSRange(location: (view.string as NSString).length, length: 0))
        let schemeRange = NSRange(location: match.range.location, length: match.displayRange.location - match.range.location)
        let hiddenGlyphs = lm.glyphRange(forCharacterRange: schemeRange, actualCharacterRange: nil)
        check(
            (0..<hiddenGlyphs.length).allSatisfy { lm.notShownAttribute(forGlyphAt: hiddenGlyphs.location + $0) },
            "collapsed again — back to hiding the scheme and path"
        )
    }

    // MARK: - Headings

    suite("a heading line styles at its own level") {
        let view = makeTextView("## Roadmap\nplain body line")
        view.applyChecklistStyling()

        guard let storage = view.textStorage else {
            check(false, "text storage exists")
            return
        }
        let headingFont = storage.attribute(.font, at: 3, effectiveRange: nil) as? NSFont
        let bodyFont = storage.attribute(.font, at: 12, effectiveRange: nil) as? NSFont

        // Bigger than the body and heavier than regular: a heading, not a
        // title-sized clone of the first line.
        check(
            (headingFont?.pointSize ?? 0) > view.baseFont.pointSize + 2,
            "heading is larger than the body"
        )
        check(headingFont?.fontDescriptor.symbolicTraits.contains(.bold) == true,
              "heading is bold")
        equal(bodyFont?.pointSize, view.baseFont.pointSize, "the body line keeps the base font")
    }

    suite("an explicit first-line heading beats the automatic title") {
        // Option B: the user asked for a heading; piling the title treatment
        // on top would flatten the level they chose.
        let heading = makeTextView("# Roadmap")
        heading.stylesFirstLineAsTitle = true
        heading.applyChecklistStyling()
        let plain = makeTextView("Roadmap")
        plain.stylesFirstLineAsTitle = true
        plain.applyChecklistStyling()

        guard let headingStorage = heading.textStorage, let plainStorage = plain.textStorage else {
            check(false, "text storage exists")
            return
        }
        let headingFont = headingStorage.attribute(.font, at: 2, effectiveRange: nil) as? NSFont
        let titleFont = plainStorage.attribute(.font, at: 2, effectiveRange: nil) as? NSFont

        check(headingFont != titleFont, "the heading does not carry the title font")
        check(
            (headingFont?.pointSize ?? 0) > (titleFont?.pointSize ?? 0),
            "it sizes by its own level instead"
        )
    }

    suite("a heading's hashes are folded out of the glyph stream") {
        let view = makeTextView("## Roadmap")
        view.applyChecklistStyling()

        guard let lm = view.layoutManager, let container = view.textContainer else {
            check(false, "layout machinery exists")
            return
        }
        lm.ensureLayout(for: container)

        // "## " is three characters; every one of them should generate a
        // glyph that occupies no layout space.
        var hidden = 0
        var visible = 0
        for glyphIndex in 0..<lm.numberOfGlyphs {
            if lm.notShownAttribute(forGlyphAt: glyphIndex) {
                hidden += 1
            } else {
                visible += 1
            }
        }
        equal(hidden, 3, "the whole marker is hidden")
        equal(visible, "Roadmap".count, "the heading text stays visible")

        // And the file still has every character: folding is display-only.
        equal(view.string, "## Roadmap", "the text itself is untouched")
    }

    suite("a heading inside a list note keeps its shape when the list converts") {
        // Conversion itself is pinned in the logic tests; this is the view
        // half: the surviving heading line still styles as a heading.
        let view = makeTextView(Checklist.convertedToList("list\n# Heading\nmilk", keyword: "list"))
        view.listKeyword = "list"
        view.applyChecklistStyling()

        equal(view.string, "list\n# Heading\n- [ ] milk", "conversion skips the heading line")
        guard let storage = view.textStorage else {
            check(false, "text storage exists")
            return
        }
        let font = storage.attribute(.font, at: 8, effectiveRange: nil) as? NSFont
        check((font?.pointSize ?? 0) > view.baseFont.pointSize + 2, "and still styles as a heading")
    }

    suite("a pasted line of thousands of parens does not kill the process") {
        // The crash reached the parser through this exact path: math is
        // recomputed for every line on every keystroke, so a single paste was
        // enough. Surviving the call is the assertion.
        let view = makeTextView("notes\n" + String(repeating: "(", count: 4000) + "\n2 + 2")
        view.recomputeMathResults()
        check(true, "recomputeMathResults returned instead of overflowing the stack")
        equal(view.string.contains(String(repeating: "(", count: 4000)), true, "the pasted text itself is left alone")
    }

    suite("pasting several lines onto a fresh checklist item does not double its marker") {
        let view = makeTextView("list\n- [ ] ")
        view.listKeyword = "list"
        view.setSelectedRange(NSRange(location: (view.string as NSString).length, length: 0))
        check(view.insertPastedListText("eggs\nmilk"), "the list-aware paste handled it")
        equal(view.string, "list\n- [ ] eggs\n- [ ] milk", "one marker per item")
    }
}

// MARK: - Background run geometry
//
// The bug class: a `.backgroundColor` wash painted a line above the words it
// belongs to. The math used to live inline inside an AppKit override, where a
// completely broken first version passed the whole suite. It is a pure
// function now, so these drive it with hand-built rects, no window server.

func runBackgroundRectTests() {
    typealias Manager = TextHeightBackgroundLayoutManager

    let body = NSFont.systemFont(ofSize: 13)
    let code = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    let bodyAscender = ceil(body.ascender)
    let bodyHeight = ceil(body.ascender - body.descender)

    suite("a rect that is already the right height is still moved onto the baseline") {
        // The exact case the first fix missed. A line-height multiple leaves
        // the rect the correct size and simply too high, so any `guard
        // rect.height > textHeight` corrects nothing at all.
        let fragment = NSRect(x: 0, y: 0, width: 300, height: 30)
        let rect = NSRect(x: 10, y: 0, width: 50, height: bodyHeight)
        let corrected = Manager.backgroundRect(
            for: rect, lineFragment: fragment, baselineOffset: 20,
            containerInset: .zero, font: body
        )

        guard let corrected else {
            check(false, "the rect overlaps the fragment, so it must be corrected")
            return
        }
        equal(corrected.origin.y, 20 - bodyAscender, "repositioned onto the baseline at offset 20")
        equal(corrected.height, bodyHeight, "height was already right and stays right")
        check(corrected.origin.y > rect.origin.y, "it moved down, off the top of the fragment")
        check(corrected != rect, "a height guard would have returned this untouched")
    }

    suite("the container inset is applied before matching and before positioning") {
        // Fragments are measured from the text container's origin, the rects
        // arrive in view space with the inset already in them. At this app's
        // 38pt hidden-header inset the two spaces do not overlap at all, so
        // forgetting the inset means nothing ever matches.
        let fragment = NSRect(x: 0, y: 0, width: 300, height: 20)
        let rect = NSRect(x: 10, y: 38, width: 50, height: 20)

        let inset = Manager.backgroundRect(
            for: rect, lineFragment: fragment, baselineOffset: 15,
            containerInset: NSSize(width: 0, height: 38), font: body
        )
        guard let inset else {
            check(false, "with the inset applied the fragment and the rect share a space")
            return
        }
        equal(inset.origin.y, 38 + 15 - bodyAscender, "positioned in the rect's own space, not 38pt away")
        check(abs(inset.midY - rect.midY) < 10, "the wash lands on the text, not a line above it")

        let ignored = Manager.backgroundRect(
            for: rect, lineFragment: fragment, baselineOffset: 15,
            containerInset: .zero, font: body
        )
        check(ignored == nil, "drop the inset and the same inputs stop matching entirely")
    }

    suite("shifting the inset shifts the corrected rect by exactly that much") {
        let fragment = NSRect(x: 0, y: 0, width: 300, height: 20)
        let noInset = Manager.backgroundRect(
            for: NSRect(x: 10, y: 0, width: 50, height: 20), lineFragment: fragment,
            baselineOffset: 15, containerInset: .zero, font: body
        )
        let withInset = Manager.backgroundRect(
            for: NSRect(x: 10, y: 38, width: 50, height: 20), lineFragment: fragment,
            baselineOffset: 15, containerInset: NSSize(width: 0, height: 38), font: body
        )
        guard let noInset, let withInset else {
            check(false, "both configurations match their fragment")
            return
        }
        equal(withInset.origin.y - noInset.origin.y, 38, "a 38pt inset moves the result exactly 38pt")
        equal(withInset.height, noInset.height, "and changes nothing about the height")
    }

    suite("a run is sized off its own font, not the line's") {
        // A code span inside a heading: the fragment is as tall as the 24pt
        // line, the run is 13pt monospaced. Sizing the wash off the line is
        // what painted a box reaching up into the line above.
        let heading = NSFont.systemFont(ofSize: 24)
        let fragment = NSRect(x: 0, y: 0, width: 300, height: 34)
        let rect = NSRect(x: 40, y: 0, width: 30, height: 34)
        let asHeading = Manager.backgroundRect(
            for: rect, lineFragment: fragment, baselineOffset: 26,
            containerInset: .zero, font: heading
        )
        let asCode = Manager.backgroundRect(
            for: rect, lineFragment: fragment, baselineOffset: 26,
            containerInset: .zero, font: code
        )
        guard let asHeading, let asCode else {
            check(false, "both fonts match the same fragment")
            return
        }
        equal(asCode.height, ceil(code.ascender - code.descender), "sized off the monospaced metrics")
        equal(asCode.origin.y, 26 - ceil(code.ascender), "and hung off the monospaced ascender")
        check(asCode.height < asHeading.height, "the 13pt run does not take the 24pt line's height")
        check(asCode.origin.y > asHeading.origin.y, "nor the 24pt line's much higher top edge")
        equal(asHeading.origin.y, 26 - ceil(heading.ascender), "the heading run answers to its own ascender")
    }

    suite("a fragment taller than its text shrinks the wash down onto the baseline") {
        let fragment = NSRect(x: 0, y: 100, width: 300, height: 40)
        let corrected = Manager.backgroundRect(
            for: NSRect(x: 0, y: 100, width: 50, height: 40), lineFragment: fragment,
            baselineOffset: 30, containerInset: .zero, font: body
        )
        guard let corrected else {
            check(false, "the rect covers the whole fragment, so it matches")
            return
        }
        equal(corrected.height, bodyHeight, "shrunk from 40pt to the text height")
        equal(corrected.origin.y, 130 - bodyAscender, "and sits on the fragment's own baseline")
        check(corrected.maxY <= fragment.maxY, "the wash stays inside the line it belongs to")
    }

    suite("x and width are never touched") {
        let corrected = Manager.backgroundRect(
            for: NSRect(x: 17.5, y: 0, width: 63.25, height: 20),
            lineFragment: NSRect(x: 0, y: 0, width: 300, height: 20),
            baselineOffset: 15, containerInset: .zero, font: body
        )
        equal(corrected?.origin.x, 17.5, "horizontal position is AppKit's business, not ours")
        equal(corrected?.width, 63.25, "and so is the width")
    }

    suite("a fragment on a different line claims nothing") {
        // Every rect is offered every fragment in the range, so the ones that
        // do not belong must say no rather than dragging the wash elsewhere.
        let corrected = Manager.backgroundRect(
            for: NSRect(x: 10, y: 0, width: 50, height: 20),
            lineFragment: NSRect(x: 0, y: 200, width: 300, height: 20),
            baselineOffset: 15, containerInset: .zero, font: body
        )
        check(corrected == nil, "a fragment 200pt away is not this rect's line")
    }

    suite("issue #24: a rect rounded into the line above still belongs to its own line") {
        // The wrapped-highlight bug. At a 1.6 multiple the fragments are
        // 28.8pt tall, so the second starts at 28.8. AppKit rounds the second
        // line's rect out to 28...58, a fraction of a point into the first
        // fragment, and "first fragment it touches" handed it to line one.
        let fragments = [
            NSRect(x: 0, y: 0, width: 300, height: 28.8),
            NSRect(x: 0, y: 28.8, width: 300, height: 28.8),
            NSRect(x: 0, y: 57.6, width: 300, height: 28.8),
        ]
        let second = NSRect(x: 0, y: 28, width: 120, height: 30)
        let third = NSRect(x: 0, y: 57, width: 120, height: 30)
        equal(Manager.owningFragment(for: second, among: fragments, containerInset: .zero), 1,
              "the second line's rect belongs to the second fragment")
        equal(Manager.owningFragment(for: third, among: fragments, containerInset: .zero), 2,
              "and the third line's to the third")
        check(Manager.backgroundRect(for: second, lineFragment: fragments[0], baselineOffset: 20,
                                     containerInset: .zero, font: body) != nil,
              "even though it does touch the first, which is how it got matched there")

        let inset = NSSize(width: 18, height: 38)
        equal(Manager.owningFragment(for: second.offsetBy(dx: 0, dy: 38), among: fragments, containerInset: inset), 1,
              "the same holds with the editor's container inset applied")
        equal(Manager.owningFragment(for: NSRect(x: 0, y: 400, width: 10, height: 20), among: fragments,
                                     containerInset: .zero), nil,
              "a rect on no fragment belongs to none")
    }
}

// MARK: - Telling a wash apart from a selection
//
// Issue #9: `fillBackgroundRectArray` is the hook for `.backgroundColor` runs
// AND the hook AppKit fills the text selection through. Correcting a wash onto
// its baseline at text height is right; doing the same to a selection collapses
// every selected line out of its fragment, which is what the report described.
// So the override has to know which call it is looking at before it touches
// anything, and that decision is pure enough to drive from here.

func runBackgroundWashDiscriminationTests() {
    typealias Manager = TextHeightBackgroundLayoutManager

    let body = NSFont.systemFont(ofSize: 13)
    let wash = NSColor.systemYellow.withAlphaComponent(0.4)

    /// "a ==highlight== line\nplain second line", with the wash already on the
    /// word, which is the state the styling pass leaves behind.
    func marked() -> NSTextStorage {
        let storage = NSTextStorage(string: "a highlight line\nplain second line")
        let whole = NSRange(location: 0, length: storage.length)
        storage.addAttribute(.font, value: body, range: whole)
        storage.addAttribute(.backgroundColor, value: wash, range: NSRange(location: 2, length: 9))
        return storage
    }

    suite("an attribute run is recognised as this layout manager's own work") {
        let storage = marked()
        check(Manager.isAttributeWash(charRange: NSRange(location: 2, length: 9), color: wash, textStorage: storage),
              "the washed word, in the colour it was washed with, is a wash")
    }

    suite("a selection is not") {
        let storage = marked()
        // What AppKit hands over for a two-line selection: one call, one range,
        // and characters carrying no `.backgroundColor` of their own.
        check(!Manager.isAttributeWash(charRange: NSRange(location: 0, length: 25),
                                       color: .selectedTextBackgroundColor, textStorage: storage),
              "a selection spanning both lines carries no background attribute")
        // An unfocused view selects in a different colour entirely, which is
        // the first reason this cannot be a comparison against one known
        // selection colour.
        check(!Manager.isAttributeWash(charRange: NSRange(location: 0, length: 25),
                                       color: .unemphasizedSelectedContentBackgroundColor, textStorage: storage),
              "and the unfocused selection colour is not special-cased either")
    }

    suite("a selection is still a selection when it happens to be the wash colour") {
        // The case a colour comparison gets wrong in the other direction: the
        // system selection colour is a moving target (accent colour, focus,
        // appearance), so a highlight can land on it by coincidence. Asking the
        // characters, not the colour, is immune.
        let storage = marked()
        check(!Manager.isAttributeWash(charRange: NSRange(location: 0, length: 25),
                                       color: wash, textStorage: storage),
              "the selected characters still do not all carry that colour")
    }

    suite("a wash whose colour happens to resemble the selection colour is still corrected") {
        let storage = NSTextStorage(string: "one highlighted word here")
        storage.addAttribute(.font, value: body, range: NSRange(location: 0, length: storage.length))
        let lookalike = NSColor.selectedTextBackgroundColor
        storage.addAttribute(.backgroundColor, value: lookalike, range: NSRange(location: 4, length: 11))
        check(Manager.isAttributeWash(charRange: NSRange(location: 4, length: 11),
                                      color: lookalike, textStorage: storage),
              "the characters carry it, so it is a wash whatever colour it is")
    }

    suite("a partly washed range is not a wash") {
        // A selection dragged out of a highlighted word arrives with the
        // attribute on its first characters only. Reading the attribute at
        // `charRange.location` alone would call that a wash and collapse the
        // selection; the whole range has to carry it.
        let storage = marked()
        check(!Manager.isAttributeWash(charRange: NSRange(location: 2, length: 14), color: wash, textStorage: storage),
              "the run ends partway through, so this call is not that run")
    }

    suite("a different colour over the same characters is not that run's wash") {
        let storage = marked()
        check(!Manager.isAttributeWash(charRange: NSRange(location: 2, length: 9),
                                       color: NSColor.systemRed, textStorage: storage),
              "same range, wrong colour: some other pass is painting this")
    }

    suite("degenerate ranges answer no rather than crashing") {
        let storage = marked()
        check(!Manager.isAttributeWash(charRange: NSRange(location: 0, length: 0), color: wash, textStorage: storage),
              "an empty range washes nothing")
        check(!Manager.isAttributeWash(charRange: NSRange(location: 400, length: 3), color: wash, textStorage: storage),
              "a range past the end of the storage is nobody's wash")
        check(!Manager.isAttributeWash(charRange: NSRange(location: 2, length: 9),
                                       color: wash, textStorage: NSTextStorage(string: "")),
              "and empty storage has no runs at all")
    }
}
