import AppKit

extension Notification.Name {
    /// Puts the palette on screen. The object is its `CommandPaletteModel`.
    static let jotPresentCommandPalette = Notification.Name("JotPresentCommandPalette")
    /// Scrolls the Screen Edge stack to a note. The object is its id.
    static let jotRequestScrollToNote = Notification.Name("JotRequestScrollToNote")
    /// Opens the share menu. The object is the text to share.
    static let jotRequestShareText = Notification.Name("JotRequestShareText")
}

extension AppDelegate {
    // MARK: - Command palette

    /// Cmd+K, from the menu or the editor.
    @objc func requestCommandPalette(_ sender: Any?) {
        guard isInterfaceVisible else {
            showInterface()
            // The panel has to have the keyboard before the menus are asked
            // which commands apply.
            DispatchQueue.main.async { [weak self] in self?.presentCommandPalette() }
            return
        }
        presentCommandPalette()
    }

    private func presentCommandPalette() {
        // Worked out now: once the palette is open its own field has the
        // keyboard, and "the focused card" is nobody.
        let isDocked = settings.displayMode.isEdgeDocked
        let target = isDocked ? focusedCardNoteID : notesManager.currentNoteID
        var items = CommandPalette.commandItems(paletteActions(noteID: target))
        if let integrations {
            items += CommandPalette.extensionItems(integrations.extensionCommands()) { [weak self] command in
                self?.typeExtensionCommand(command.name)
            }
        }
        items += CommandPalette.noteItems(notesManager.notes) { [weak self] in self?.goToNote(id: $0) }
        let model = CommandPaletteModel(
            items: items, recents: paletteRecents, currentNoteID: isDocked ? nil : target
        ) { [weak self] text in
            guard let self else { return }
            self.notesManager.appendNote()
            self.notesManager.currentText = text
            self.notesManager.flush()
            self.goToNote(id: self.notesManager.currentNoteID)
        }
        NotificationCenter.default.post(name: .jotPresentCommandPalette, object: model)
    }

    private func paletteActions(noteID: UUID?) -> [PaletteCommandID: PaletteAction] {
        var actions = NSApp.mainMenu.map(MenuCommands.actions(in:)) ?? [:]
        let note = noteID.flatMap { id in notesManager.notes.first { $0.id == id } }
        let hasText = note.map { !$0.isBlank } ?? false

        actions[.copyNote] = PaletteAction(isAvailable: hasText) { [weak self] in
            guard let self, let note else { return }
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(note.text, forType: .string)
            ChecklistTextView.didWritePasteboard?(pasteboard)
            self.notesManager.reminderConfirmation = "Note copied"
        }
        actions[.shareNote] = PaletteAction(isAvailable: hasText) {
            NotificationCenter.default.post(name: .jotRequestShareText, object: note?.text)
        }
        actions[.renameFile] = PaletteAction(isAvailable: hasText && notesManager.notesFolder != nil) { [weak self] in
            guard let self, let id = note?.id else { return }
            self.notesManager.reminderConfirmation = self.notesManager.renameFileToMatchTitle(noteID: id)
                .map { "File is now \($0)" } ?? "The file couldn't be renamed"
        }
        actions[.moveNotesFolder] = PaletteAction(isAvailable: notesManager.notesFolder != nil) { [weak self] in
            guard let self else { return }
            NotesFolderPanel.move(self.notesManager)
        }

        for (command, pane) in [
            (PaletteCommandID.generalSettings, SettingsCategory.general), (.appearanceSettings, .appearance),
            (.typographySettings, .typography), (.notesAndTimersSettings, .notesAndTimers),
            (.shortcutsSettings, .shortcuts), (.privacySettings, .privacy),
        ] {
            actions[command] = PaletteAction { [weak self] in self?.openPreferences(pane: pane) }
        }

        noteMenus.addPaletteActions(to: &actions, noteID: noteID)
        integrations?.addPaletteActions(to: &actions, over: panel.contentView)
        return actions
    }

    // MARK: - Opening notes

    /// File › Today's Note, and the palette's.
    @objc func openTodaysNote(_ sender: Any?) {
        goToNote(id: notesManager.openDailyNote())
    }

    func openPinnedNote(_ number: Int) {
        guard let note = PinnedNotes.note(for: number, in: notesManager.notes) else {
            notesManager.reminderConfirmation = "Nothing is pinned to ⌘\(number)"
            return
        }
        goToNote(id: note.id)
    }

    /// The hotkey, and `jot://toggle`, which stands in for it. As
    /// `toggleVisibility`, but coming from hidden it also picks the note: the
    /// one tied to what the user is doing, else a fresh one after a while
    /// away, else the note that was open.
    func hotKeyPressed() {
        guard !isInterfaceVisible else { return toggleVisibility() }
        let hidden = hiddenSince
        let notes = notesManager.notes
        let shown = notesManager.currentNoteID
        // Asked before the window shows, while the other app is still in
        // front, and never waited for.
        tiedNotes.noteForHotKey { [weak self] id in
            // Typing or changing note in the moment it took settles it.
            guard let self, self.notesManager.currentNoteID == shown, self.notesManager.notes == notes else { return }
            if let id {
                if id != shown || self.settings.displayMode.isEdgeDocked { self.goToNoteOnceShown(id) }
            } else if self.notesManager.openFreshNoteIfIdle(
                after: self.settings.freshNoteDelay, hiddenSince: hidden, tiedNoteMatched: false,
                isEditing: (self.panel.firstResponder as? NSTextView)?.hasMarkedText() ?? false
            ) {
                self.goToNoteOnceShown(self.notesManager.currentNoteID)
            }
        }
        showInterface()
    }

    /// The answer can come before the window does.
    private func goToNoteOnceShown(_ id: UUID?) {
        guard !isInterfaceVisible else { return goToNote(id: id) }
        if let id { notesManager.goToNote(id: id) }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isInterfaceVisible else { return }
            self.goToNote(id: id)
        }
    }

    /// Opens a note wherever notes are showing, and gives it the keyboard.
    func goToNote(id: UUID?) {
        guard let id else { return }
        guard settings.displayMode.isEdgeDocked else {
            notesManager.goToNote(id: id)
            if isInterfaceVisible { panel.focusEditor() } else { showInterface() }
            return
        }
        if !isInterfaceVisible { showInterface() }
        NotificationCenter.default.post(name: .jotRequestScrollToNote, object: id)
        // A card for a note made a moment ago does not exist until SwiftUI
        // has had its turn.
        DispatchQueue.main.async { [weak self] in
            guard let self, let content = self.panel.contentView,
                  let card = Self.editor(of: id, in: content) else { return }
            self.panel.makeFirstResponder(card)
        }
    }

    private static func editor(of id: UUID, in view: NSView) -> ChecklistTextView? {
        if let editor = view as? ChecklistTextView, editor.noteID == id { return editor }
        for subview in view.subviews {
            if let found = editor(of: id, in: subview) { return found }
        }
        return nil
    }

    /// Writes `::name` on a line of its own and runs it, so a command that
    /// needs more than its name leaves the line there to finish.
    private func typeExtensionCommand(_ name: String) {
        guard let editor = panel.firstResponder as? ChecklistTextView else { return }
        let text = editor.string as NSString
        let caret = min(editor.selectedRange().location, text.length)
        var contentsEnd = 0, lineStart = 0
        text.getLineStart(&lineStart, end: nil, contentsEnd: &contentsEnd, for: NSRange(location: caret, length: 0))
        let isBlankLine = text.substring(with: NSRange(location: lineStart, length: contentsEnd - lineStart))
            .trimmingCharacters(in: .whitespaces).isEmpty
        let line = (isBlankLine ? "" : "\n") + "::" + name
        let end = contentsEnd + (line as NSString).length
        editor.replace(range: NSRange(location: contentsEnd, length: 0), with: line, selecting: NSRange(location: end, length: 0))
        NotificationCenter.default.post(name: .jotRunExtensionCommand, object: editor)
    }
}
