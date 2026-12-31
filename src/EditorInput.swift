import AppKit
import Carbon.HIToolbox

/// What keys do: shortcuts, Return, Tab, paste, and images dropped or pasted in.
extension ChecklistTextView {
    /// Handles this app's own shortcuts directly.
    ///
    /// The main menu is not displayed outside Dock mode, and relying on it to
    /// dispatch key equivalents there is a bet not worth making. Handling them
    /// here means Cmd+L and Shift-Cmd-V behave the same in every display mode.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.shortcutModifiers
        let key = event.charactersIgnoringModifiers?.lowercased()
        // AppKit offers key equivalents to every view in the window, focused
        // or not. Anything that edits this note's text must check that the
        // note is what has the keyboard, or it reaches over the find bar or
        // any other field (issue #18: Cmd+V in the find bar pasted into the
        // note). No window: the headless tests, where the view is the editor.
        let isFocusedEditor = window == nil || window?.firstResponder === self

        // Shift+Cmd+K starts or stops Collect Clipboard. Posted, like the
        // chords below, because AppDelegate owns the collector and the model.
        if flags == [.command, .shift], key == "k", isFocusedEditor {
            NotificationCenter.default.post(name: .jotToggleClipboardCollection, object: nil)
            return true
        }
        if flags == [.command], key == "k", isFocusedEditor {
            NotificationCenter.default.post(name: .jotRequestCommandPalette, object: nil)
            return true
        }
        // Cmd+Return runs a `::command` line. Claimed only when the caret's
        // line really is one, so Cmd+Return everywhere else is untouched.
        if flags == [.command], isFocusedEditor, event.keyCode == UInt16(kVK_Return) || event.keyCode == UInt16(kVK_ANSI_KeypadEnter) {
            let ns = parsedText
            let line = ns.substring(with: ns.lineRange(for: NSRange(location: min(selectedRange().location, ns.length), length: 0)))
            if ExtensionHost.parseInvocation(line) != nil {
                NotificationCenter.default.post(name: .jotRunExtensionCommand, object: self)
                return true
            }
        }

        if flags == [.command, .shift], key == "v", isFocusedEditor {
            extractTextFromClipboardImage(nil)
            return true
        }
        // Ctrl-Cmd-Up/Down moves the line; in a list, the item among its
        // siblings, the Apple Notes convention. Only the focused view acts
        // (Screen Edge mode has one per card). Moving the note itself is
        // Option-Cmd-Up/Down, below.
        if flags == [.command, .control],
           event.keyCode == UInt16(kVK_UpArrow) || event.keyCode == UInt16(kVK_DownArrow),
           isFocusedEditor {
            run(event.keyCode == UInt16(kVK_UpArrow) ? .moveUp : .moveDown)
            return true
        }
        if flags == [.command], key == "d", isFocusedEditor {
            run(.duplicate)
            return true
        }
        // Shift-Cmd-Delete: Delete Note. Never plain Cmd-Delete, which is the
        // text view's delete-to-start-of-line. Posted with this editor's note,
        // and only from the focused editor: every card's text view is offered
        // the key equivalent, and the first to claim it would win.
        if flags == [.command, .shift], event.keyCode == UInt16(kVK_Delete),
           window == nil || window?.firstResponder === self {
            NotificationCenter.default.post(name: .jotRequestDeleteNote, object: noteID)
            return true
        }
        // Option-Cmd-Up/Down walk the current note through the list, the
        // same chord family as Option-Cmd-Left/Right below (Ctrl-Cmd-Up/Down
        // is left to list items, as in Apple Notes). Like Cmd+N and
        // Cmd+Shift+F below, this posts rather than acts: the text view
        // exists in every display mode, and AppDelegate owns the one
        // NotesManager along with the knowledge of whether the panel shows.
        if flags == [.command, .option] {
            if event.keyCode == UInt16(kVK_UpArrow) {
                NotificationCenter.default.post(name: .jotRequestMoveNoteUp, object: nil)
                return true
            }
            if event.keyCode == UInt16(kVK_DownArrow) {
                NotificationCenter.default.post(name: .jotRequestMoveNoteDown, object: nil)
                return true
            }
        }
        // Cmd-Option-Left/Right switch which note is showing, the keyboard
        // equivalent of a two-finger swipe. It matches Safari/Chrome's own
        // Cmd-Option-Left/Right tab-switching muscle memory. Same posting
        // pattern as the move above.
        if flags == [.command, .option] {
            if event.keyCode == UInt16(kVK_RightArrow) {
                NotificationCenter.default.post(name: .jotRequestNextNote, object: nil)
                return true
            }
            if event.keyCode == UInt16(kVK_LeftArrow) {
                NotificationCenter.default.post(name: .jotRequestPreviousNote, object: nil)
                return true
            }
        }
        // Cmd+V is routed here too. The main menu is not displayed outside Dock
        // mode, and if it is not consulted for key equivalents then the paste
        // override is never reached at all.
        if flags == [.command], key == "v" {
            if isFocusedEditor {
                paste(nil)
                return true
            }
            // Another field has the keyboard. Hand it the paste through the
            // responder chain rather than leaving it to the main menu, which
            // is not consulted outside Dock mode.
            if NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: self) {
                return true
            }
        }
        // Cmd+C is claimed only for the case that would otherwise be missed:
        // the caret inside a code block, in a display mode with no main menu
        // to dispatch the Edit menu's Copy. Every other Cmd+C falls through to
        // the standard copy exactly as before, and the first-responder check
        // keeps this from reaching over the find bar's own copy.
        if flags == [.command], key == "c", window?.firstResponder === self,
           copyWholeCodeBlock() {
            return true
        }
        if flags == [.command], key == "l", isFocusedEditor {
            toggleChecklist(nil)
            return true
        }
        if flags == [.command, .shift], key == "h", isFocusedEditor {
            toggleHighlight(nil)
            return true
        }
        // Markdown markers, not font traits: the note is plain text, and
        // `usesFontPanel` is off, so there is no Font menu competing for
        // these. First-responder check for the same reason as Cmd+C above.
        if flags == [.command], key == "b", window == nil || window?.firstResponder === self {
            toggleBold(nil)
            return true
        }
        if flags == [.command], key == "i", window == nil || window?.firstResponder === self {
            toggleItalic(nil)
            return true
        }
        // Cmd+1 to 9 open pinned notes. By the digit typed, not the key: the
        // number row on a French keyboard types digits only with Shift, and
        // without it holds Cmd+-, which is Smaller. (Shift+1 is "!" on the
        // layouts where digits need no Shift, so nothing else is caught.)
        if flags == [.command] || flags == [.command, .shift], let key, let number = Int(key), PinnedNotes.numbers.contains(number) {
            NotificationCenter.default.post(name: .jotRequestPinnedNote, object: number)
            return true
        }
        if flags == [.command], key == "n" {
            NotificationCenter.default.post(name: .jotRequestNewNote, object: nil)
            return true
        }
        // Format › Font › Bigger (Cmd-+, and Cmd-= so Shift isn't needed),
        // Smaller, Actual Size. + usually arrives with Shift held.
        if let size = Self.textSizeCommand(flags: flags, key: key) {
            NotificationCenter.default.post(name: .jotRequestTextSize, object: size.rawValue)
            return true
        }
        if flags == [.command], key == "/" {
            NotificationCenter.default.post(name: .jotRequestToggleChrome, object: nil)
            return true
        }
        if flags == [.command, .shift], key == "f" {
            NotificationCenter.default.post(name: .jotRequestGlobalSearch, object: nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    /// The main menu is hidden outside Dock mode, so the note commands are
    /// appended here too; see `EditorContextMenu`. A copy, so the additions
    /// never accumulate on a menu AppKit may hand out again.
    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = (super.menu(for: event)?.copy() as? NSMenu) ?? NSMenu()
        EditorContextMenu.append(to: menu, for: self)
        return menu
    }

    static func textSizeCommand(flags: NSEvent.ModifierFlags, key: String?) -> TextSizeCommand? {
        switch (flags, key) {
        case ([.command], "="), ([.command], "+"), ([.command, .shift], "+"): return .bigger
        case ([.command], "-"): return .smaller
        case ([.command], "0"): return .actualSize
        default: return nil
        }
    }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        // Both are no-ops inside a code block, so the menu says so instead of
        // offering a command that would do nothing.
        if item.action == #selector(toggleChecklist(_:)) { return !isSelectionInCode }
        if item.action == #selector(toggleHighlight(_:)) { return !isSelectionInCode }
        if item.action == #selector(toggleBold(_:)) { return !isSelectionInCode }
        if item.action == #selector(toggleItalic(_:)) { return !isSelectionInCode }
        if item.action == #selector(extractTextFromClipboardImage(_:)) { return true }
        if item.action == #selector(runLineTool(_:)) { return LineTools.Tool(rawValue: item.tag).map(canRun) ?? false }
        return super.validateUserInterfaceItem(item)
    }

    // MARK: - Return

    override func insertNewline(_ sender: Any?) {
        // Nothing continues itself inside a code block: no checklist items, no
        // ordered numbering. Return inserts a newline and that is all.
        guard !isSelectionInCode else {
            super.insertNewline(sender)
            return
        }

        let selection = selectedRange()
        guard selection.length == 0, (string as NSString).length > 0 else {
            super.insertNewline(sender)
            return
        }

        let lineRange = contentRange(forLineAt: selection.location)
        let line = (string as NSString).substring(with: lineRange)

        // An ordered-list line (`1.`) continues its own sequence
        // ahead of checklist-mode conversion, so typing `1.` inside a list
        // note keeps its shape instead of being wrapped as `- [ ] 1. …`.
        // Mid-line carets fall through to an ordinary newline: splitting an
        // item in half is not the moment to invent renumbering.
        if selection.location == lineRange.location + lineRange.length,
           let outcome = OrderedList.newline(inLine: line) {
            switch outcome {
            case .exitList(let replacement):
                replace(
                    range: lineRange,
                    with: replacement,
                    selecting: NSRange(location: lineRange.location + (replacement as NSString).length, length: 0)
                )
            case .continueList(let insertion):
                replace(
                    range: selection,
                    with: insertion,
                    selecting: NSRange(location: selection.location + (insertion as NSString).length, length: 0)
                )
            }
            return
        }

        // In list mode a plain line becomes an item as soon as you leave it,
        // so the whole note stays a list without any markers being typed.
        // Not while a code block is being typed, whose opening line would
        // otherwise become an item and never open anything.
        if isListMode, !CodeFence.isDelimiter(line),
           !CodeFence.isBelowOpenFence(lineRange.location, in: string as NSString),
           lineRange.location > 0,
           Checklist.item(in: line) == nil,
           !line.trimmingCharacters(in: .whitespaces).isEmpty {
            let indent = Checklist.leadingWhitespace(of: line)
            let converted = Checklist.render(
                indent: indent,
                isChecked: false,
                body: String(line.dropFirst(indent.count))
            )
            // One edit, so one undo step covers both halves.
            let replacement = converted + "\n" + Checklist.emptyItem(indent: indent)
            replace(
                range: lineRange,
                with: replacement,
                selecting: NSRange(
                    location: lineRange.location + (replacement as NSString).length,
                    length: 0
                )
            )
            return
        }

        // A plain `- ` bullet continues itself the way the two markers above
        // do. It sits below list-mode conversion rather than above it like the
        // ordered branch: inside a checklist note the mode's promise is that
        // every line becomes an item, and `1.` has no checkbox equivalent to
        // be wrapped into while a dash does. End-of-line only, for both
        // outcomes — mid-line the ordered branch leaves the text alone, and
        // emptying a marker the caret is standing inside of is the surprising
        // half of the two behaviours, not the one worth copying.
        if selection.location == lineRange.location + lineRange.length,
           let outcome = Bullet.newline(inLine: line) {
            switch outcome {
            case .exitList(let replacement):
                replace(
                    range: lineRange,
                    with: replacement,
                    selecting: NSRange(location: lineRange.location + (replacement as NSString).length, length: 0)
                )
            case .continueList(let insertion):
                replace(
                    range: selection,
                    with: insertion,
                    selecting: NSRange(location: selection.location + (insertion as NSString).length, length: 0)
                )
            }
            return
        }

        guard let outcome = Checklist.newline(inLine: line) else {
            super.insertNewline(sender)
            return
        }

        switch outcome {
        case .exitList(let replacement):
            replace(
                range: lineRange,
                with: replacement,
                selecting: NSRange(location: lineRange.location + (replacement as NSString).length, length: 0)
            )

        case .continueList(let insertion):
            // Splitting mid-item and guessing what the remainder should become
            // is worse than just inserting a plain newline there.
            guard selection.location == lineRange.location + lineRange.length else {
                super.insertNewline(sender)
                return
            }
            replace(
                range: selection,
                with: insertion,
                selecting: NSRange(location: selection.location + (insertion as NSString).length, length: 0)
            )
        }
    }

    // MARK: - Nesting

    override func insertTab(_ sender: Any?) {
        // Tab indents checklist items everywhere else; in a code block it is
        // just a tab, which is what indenting code with it should do.
        if isSelectionInCode || !indentSelection(by: 1) { super.insertTab(sender) }
    }

    override func insertBacktab(_ sender: Any?) {
        if isSelectionInCode || !indentSelection(by: -1) { super.insertBacktab(sender) }
    }

    private func indentSelection(by levels: Int) -> Bool {
        let ns = string as NSString
        guard ns.length > 0 else { return false }

        let selection = selectedRange()
        let lineRange = ns.lineRange(for: selection)
        let block = ns.substring(with: lineRange)
        guard let updated = Checklist.indented(block: block, by: levels, skipping: fencedLines(in: lineRange)) else { return false }

        let unit = (Checklist.indentUnit as NSString).length
        let newSelection = selection.length > 0
            ? NSRange(location: lineRange.location, length: (updated as NSString).length)
            : NSRange(location: max(lineRange.location, selection.location + (levels > 0 ? unit : -unit)), length: 0)

        replace(range: lineRange, with: updated, selecting: newSelection)
        return true
    }

    // MARK: - Images in, text out

    /// Accepts an image dropped anywhere in the note and replaces it with the
    /// text Vision reads out of it.
    func enableImageDrops() {
        registerForDraggedTypes([.fileURL, .tiff, .png])
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        TextRecognition.image(from: sender.draggingPasteboard) != nil
            ? .copy
            : super.draggingEntered(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let image = TextRecognition.image(from: sender.draggingPasteboard) else {
            return super.performDragOperation(sender)
        }

        let point = convert(sender.draggingLocation, from: nil)
        let index = characterIndexForInsertion(at: point)
        // Option-drop reads the image as text; a plain drop keeps the image.
        if NSEvent.modifierFlags.contains(.option) {
            recognize(image, insertingAt: index)
        } else {
            insertImage(image, at: index)
        }
        return true
    }

    /// Cmd+V inserts an image on the clipboard as an image.
    ///
    /// Text extraction used to live here, but pasting a screenshot to *keep* it
    /// is the more common intent, so OCR moved to its own command.
    override func paste(_ sender: Any?) {
        if TextRecognition.containsImage(.general),
           let image = TextRecognition.image(from: .general) {
            insertImage(image, at: selectedRange().location)
            return
        }
        if let pasted = NSPasteboard.general.string(forType: .string),
           insertPastedListText(pasted) || insertAtImageEdge(pasted) {
            return
        }
        super.paste(sender)
    }

    /// The list-note half of `paste(_:)`, split out so it can be driven
    /// without touching the real clipboard. False means "paste normally".
    func insertPastedListText(_ pasted: String) -> Bool {
        guard !isSelectionInCode else { return false }
        let range = clamped(selectedRange())
        let ns = string as NSString
        let lineStart = ns.lineRange(for: NSRange(location: range.location, length: 0)).location
        let linePrefix = ns.substring(with: NSRange(location: lineStart, length: range.location - lineStart))
        guard let converted = Checklist.pastedAsListItems(pasted, into: string, keyword: listKeyword, linePrefix: linePrefix)
        else { return false }
        replace(
            range: range,
            with: converted,
            selecting: NSRange(location: range.location + (converted as NSString).length, length: 0)
        )
        return true
    }

    /// Shift-Cmd-V: read the clipboard image as text instead of inserting it.
    @objc func extractTextFromClipboardImage(_ sender: Any?) {
        guard let image = TextRecognition.image(from: .general) else {
            NSSound.beep()
            return
        }
        recognize(image, insertingAt: selectedRange().location)
    }

    /// Saves the image beside the notes and drops a markdown reference to it on
    /// its own line. The note stays plain text.
    ///
    /// On a list item the image becomes an item of the same list: an empty
    /// item takes it as its content, any other item gets a new item below it
    /// holding the image, with the caret after the image so Return carries
    /// on the list. In a list note an image always lands as an item.
    func insertImage(_ image: NSImage, at index: Int) {
        do {
            let path = try Attachments.save(image)
            let markdown = Attachments.markdown(path: path, width: Attachments.defaultWidth(for: image))
            let (location, insertion) = imageInsertion(of: markdown, at: index)
            replace(
                range: NSRange(location: location, length: 0),
                with: insertion,
                selecting: NSRange(location: location + (insertion as NSString).length, length: 0)
            )
        } catch {
            NSSound.beep()
            let alert = NSAlert()
            alert.messageText = "Could not save that image"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }

    /// Where an image's markdown goes for an insertion at `index`, and the
    /// text inserted there. See `insertImage(_:at:)`.
    func imageInsertion(of markdown: String, at index: Int) -> (location: Int, text: String) {
        let ns = string as NSString
        let location = min(max(0, index), ns.length)
        let lineStart = ns.lineRange(for: NSRange(location: location, length: 0)).location
        var lineEnd = location
        while lineEnd < ns.length, ns.character(at: lineEnd) != 0x0A { lineEnd += 1 }
        let line = ns.substring(with: NSRange(location: lineStart, length: lineEnd - lineStart))

        let isInCode = isCodeMode || isInFence(NSRange(location: location, length: 0))
        if !isInCode, let body = Self.listItemBody(of: line) {
            if body.trimmingCharacters(in: .whitespaces).isEmpty {
                let separator = line.hasSuffix(" ") || line.hasSuffix("\t") ? "" : " "
                return (lineEnd, separator + markdown)
            }
            if let next = Self.nextItemInsertion(after: line) {
                return (lineEnd, next + markdown)
            }
        }
        if !isInCode, isListMode, lineStart > 0, line.trimmingCharacters(in: .whitespaces).isEmpty {
            return (lineStart, Checklist.emptyItem(indent: Checklist.leadingWhitespace(of: line)) + markdown)
        }
        if !isInCode, isListMode {
            return (lineEnd, "\n" + Checklist.emptyItem(indent: lineStart > 0 ? Checklist.leadingWhitespace(of: line) : "") + markdown)
        }

        let needsLeadingBreak = location > 0 && ns.character(at: location - 1) != 0x0A
        return (location, (needsLeadingBreak ? "\n" : "") + markdown + "\n")
    }

    private func recognize(_ image: NSImage, insertingAt index: Int) {
        Task { @MainActor in
            do {
                let recognised = try await TextRecognition.recognizeText(in: image)
                let insertion = recognised.hasSuffix("\n") ? recognised : recognised + "\n"
                let target = NSRange(location: min(index, (self.string as NSString).length), length: 0)
                self.replace(
                    range: target,
                    with: insertion,
                    selecting: NSRange(location: target.location + (insertion as NSString).length, length: 0)
                )
            } catch {
                NSSound.beep()
                NSLog("Jot: text recognition failed: \(error.localizedDescription)")
            }
        }
    }
}
