import AppKit
import Foundation

// The Cmd+K palette: matching and its order, what an empty field shows, what
// is remembered, and that the command catalogue agrees with the real menus.
// The overlay is a thin shell over these; tests/ui/CommandPaletteUITests.swift
// drives it in a window.

/// Holds the recents in memory, so the many short-lived ones here do not each
/// leave a file in ~/Library/Preferences.
private final class MemoryDefaults: UserDefaults {
    private var values: [String: Any] = [:]
    override func set(_ value: Any?, forKey key: String) { values[key] = value }
    override func stringArray(forKey key: String) -> [String]? { values[key] as? [String] }
}

private func scratchDefaults() -> UserDefaults { MemoryDefaults() }

private func score(_ query: String, _ title: String, keywords: [String] = []) -> Int? {
    PaletteMatch.find(PaletteQuery(query), in: PaletteText(title),
                      keywords: keywords.flatMap { PaletteQuery($0).words })?.score
}

/// The letters of `title` that `query` emphasises.
private func matched(_ query: String, _ title: String) -> String? {
    let characters = Array(title)
    return PaletteMatch.find(PaletteQuery(query), in: PaletteText(title)).map { String($0.offsets.map { characters[$0] }) }
}

private func note(_ title: String) -> PaletteItem {
    PaletteItem(id: "note:\(title)", kind: .note, title: title) {}
}

private func allCommands(run: @escaping (PaletteCommandID) -> Void = { _ in }) -> [PaletteItem] {
    CommandPalette.commandItems(Dictionary(uniqueKeysWithValues: PaletteCommandID.allCases.map { id in
        (id, PaletteAction { run(id) })
    }))
}

private func titles(_ items: [PaletteItem], typing query: String, recents: PaletteRecents? = nil) -> [String] {
    let model = CommandPaletteModel(items: items, recents: recents ?? PaletteRecents(defaults: scratchDefaults()))
    model.query = query
    return model.rows.map(\.item.title)
}

func runCommandPaletteTests() {
    paletteMatchingSuites()
    paletteModelSuites()
    paletteLabelSuites()
    paletteCatalogueSuites()
    MainActor.assumeIsolated {
        paletteMenuSuites()
        paletteFocusSuites()
    }
    palettePerformanceSuite()
}

private func paletteMatchingSuites() {
    suite("palette matching: exact, prefix, word start, initials, then letters in order") {
        let ranked = [
            score("note", "Note"), score("note", "Notes and queries"), score("note", "Delete Note"),
            score("dn", "Delete Note"), score("ote", "Delete Note"), score("dlt", "Delete Note"),
        ]
        check(ranked.allSatisfy { $0 != nil }, "every kind matches: \(ranked)")
        equal(ranked.compactMap { $0 }, ranked.compactMap { $0 }.sorted(by: >), "each kind beats the next")
        equal(Set(ranked.compactMap { $0 }).count, ranked.count, "with no ties between kinds")
    }

    suite("palette matching: case, accents, apostrophes and ellipses do not matter") {
        equal(score("CAFE", "café"), PaletteMatch.Band.exact, "accents in the title")
        equal(score("café", "Cafe"), PaletteMatch.Band.exact, "accents in the query")
        equal(score("angstrom", "Ångström"), PaletteMatch.Band.exact, "å is an a")
        equal(score("todays", "Today's Note"), PaletteMatch.Band.prefix, "no apostrophe typed")
        equal(score("today’s", "Today's Note"), PaletteMatch.Band.prefix, "a curly one typed")
        equal(score("settings", "Settings…"), PaletteMatch.Band.exact, "the ellipsis is not part of the name")
    }

    suite("palette matching: several words") {
        equal(matched("app not", "Sync to Apple Notes"), "AppNot", "each begins a word")
        equal(matched("note delete", "Delete Note"), "DeleteNote", "in either order")
        check(score("delete note", "Delete Note")! > score("note delete", "Delete Note")!, "though in order is better")
        equal(score("note note", "Delete Note"), nil, "one word is not used twice")
        equal(score("  delete   note ", "Delete Note"), PaletteMatch.Band.exact, "spare spaces are ignored")
    }

    suite("palette matching: loose matches stay close to what was meant") {
        equal(matched("chklst", "Toggle Checklist"), "Chklst", "dropped vowels")
        equal(matched("expmd", "Export Note as Markdown…"), "ExpMd", "across words")
        equal(score("xport", "Export"), PaletteMatch.Band.inside, "a missing first letter")
        equal(score("dark", "Did anyone ask Rick about the kitchen"), nil,
              "letters strewn across a sentence are not a match")
        equal(score("x", "Export"), nil, "one letter has to begin a word")
        equal(matched("議", "来週会議"), "議", "except where words are written without spaces")
    }

    suite("palette matching: keywords find what the title does not say") {
        equal(score("dark", "Appearance Settings", keywords: ["dark"]), PaletteMatch.Band.keyword, "a whole keyword")
        equal(score("dar", "Appearance Settings", keywords: ["dark"]), PaletteMatch.Band.keywordPrefix, "part of one")
        check(score("dark appear", "Appearance Settings", keywords: ["dark"]) != nil, "mixed with the title")
        equal(score("d", "Appearance Settings", keywords: ["dark"]), nil, "one letter is too little to go on")
        equal(titles(allCommands(), typing: "dark").first, "Appearance Settings", "dark finds Appearance")
        equal(titles(allCommands(), typing: "ocr").first, "Extract Text from Image", "ocr finds Extract Text")
        equal(titles(allCommands() + [note("Dark chocolate")], typing: "dark").first, "Dark chocolate",
              "a note really called that comes first")
    }

    suite("palette matching: odd input") {
        equal(score("", "Note"), nil, "nothing typed")
        equal(score("…'", "Note"), nil, "only ignored characters")
        equal(score("note", ""), nil, "an empty title")
        equal(matched("fam", "👨‍👩‍👧 family"), "fam", "offsets count characters, not code points")
        equal(matched("straße", "Straße 5"), "Straße", "a letter that folds to two is one letter to emphasise")
    }
}

private func paletteModelSuites() {
    suite("palette: New note is last, and only when something is typed") {
        var created: [String] = []
        let model = CommandPaletteModel(items: allCommands() + [note("Milk run")],
                                        recents: PaletteRecents(defaults: scratchDefaults())) { created.append($0) }
        check(!model.rows.contains { $0.item.kind == .newNote }, "not in an empty field")
        model.query = "   "
        check(!model.rows.contains { $0.item.kind == .newNote }, "nor for spaces")
        model.query = " milk "
        equal(model.rows.last?.item.title, "New note: milk", "last, with the text trimmed")
        equal(model.rows.filter { $0.item.kind == .newNote }.count, 1, "once")
        equal(model.selectedRow?.item.title, "Milk run", "Return opens the match, not a new note")
        model.query = "zzzqqq"
        equal(model.rows.map(\.item.kind), [.newNote], "nothing matches: it is all there is")
        equal(model.selection.index, 0, "and Return makes the note")
        model.choose(model.rows[0])?()
        equal(created, ["zzzqqq"], "with what was typed")
    }

    suite("palette: text too long to be a title only offers a new note") {
        let long = String(repeating: "a", count: CommandPalette.titleLength + 1)
        let model = CommandPaletteModel(items: CommandPalette.noteItems([Note(text: long + "b")]) { _ in },
                                        recents: PaletteRecents(defaults: scratchDefaults())) { _ in }
        model.query = long
        equal(model.rows.map(\.item.kind), [.newNote], "a pasted page does not match a cut-off title")
    }

    suite("palette: unwired and unavailable commands are not listed") {
        let items = CommandPalette.commandItems([
            .newNote: PaletteAction {},
            .deleteNote: PaletteAction(isAvailable: false) {},
            .tieToWebsite: PaletteAction(title: "Tie Note to GitHub", isAvailable: true) {},
        ])
        let recents = PaletteRecents(defaults: scratchDefaults())
        equal(titles(items, typing: "note", recents: recents), ["New Note", "Tie Note to GitHub"], "two of three, no gaps")
        equal(titles(items, typing: "delete", recents: recents), [], "unavailable: not even greyed")
        equal(titles(items, typing: "today", recents: recents), [], "unwired: not there")
        equal(titles(items, typing: "github", recents: recents), ["Tie Note to GitHub"], "the shell's title is searched")
        equal(titles(items, typing: "website", recents: recents), ["Tie Note to GitHub"], "and the keywords still work")
    }

    suite("palette: equal matches put the recently used one first, then commands") {
        let recents = PaletteRecents(defaults: scratchDefaults())
        let items = [note("New shoelaces"), note("New phone")] + allCommands()
        equal(titles(items, typing: "new", recents: recents), ["New Note", "New phone", "New shoelaces"],
              "command, then the shorter title, and no Move Note Down")
        recents.record(items[0])
        equal(titles(items, typing: "new", recents: recents).first, "New shoelaces", "the one last opened leads")
        equal(titles(items, typing: "new note", recents: recents).first, "New Note", "but never beats a better match")
    }

    suite("palette: a flood of notes never pushes out a command") {
        let notes = (0..<500).map { note("Set \($0)") }
        let found = titles(notes + allCommands(), typing: "set")
        equal(found.filter { $0.hasPrefix("Set ") }.count, CommandPaletteModel.noteLimit, "notes are capped")
        check(found.contains("Appearance Settings"), "commands are all there")
    }

    suite("palette: an empty field shows recent commands, then recent notes") {
        let recents = PaletteRecents(defaults: scratchDefaults())
        let notes = (1...12).map { Note(text: "Note \($0)") }
        let items = allCommands() + CommandPalette.noteItems(notes) { _ in }
        func rows(current: UUID? = nil) -> [PaletteRow] {
            CommandPaletteModel(items: items, recents: recents, currentNoteID: current).rows
        }
        func shown(_ kind: PaletteItem.Kind, current: UUID? = nil) -> [String] {
            rows(current: current).filter { $0.item.kind == kind }.map(\.item.title)
        }
        equal(shown(.command), ["New Note", "Today's Note", "Search All Notes…", "Toggle Checklist", "Settings…"],
              "nothing used yet: a few to start with")
        equal(shown(.note).first, "Note 12", "nothing opened yet: the newest note")
        equal(shown(.note).count, CommandPaletteModel.recentNoteCount, "a screenful, not all of them")

        let byID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
        recents.record(byID[PaletteCommandID.bold.rawValue]!)
        recents.record(byID[PaletteCommandID.help.rawValue]!)
        recents.noteShown(notes[2].id)
        recents.noteShown(notes[4].id)
        equal(Array(shown(.command).prefix(3)), ["Jot Help", "Bold", "New Note"], "last used first, then the starters")
        equal(shown(.command).count, CommandPaletteModel.recentCommandCount, "still five")
        equal(Array(shown(.note).prefix(3)), ["Note 5", "Note 3", "Note 12"], "last seen first, then the newest")
        equal(shown(.note, current: notes[4].id).first, "Note 3", "the note on screen is not offered")
        equal(rows().compactMap(\.header), ["Commands", "Recent Notes"], "each group is headed once")
    }

    suite("palette: recents survive a relaunch, are capped, and never offer to destroy") {
        let name = "jot-palette-tests"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        defer { defaults.removePersistentDomain(forName: name) }
        let recents = PaletteRecents(defaults: defaults)
        for item in allCommands() { recents.record(item) }
        equal(PaletteRecents(defaults: defaults).commandIDs.count, PaletteRecents.limit, "capped, read back from defaults")
        let dangerous: [PaletteCommandID] = [.deleteNote, .emptyRecentlyDeleted, .quit]
        for id in dangerous {
            let fresh = PaletteRecents(defaults: scratchDefaults())
            fresh.record(allCommands().first { $0.id == id.rawValue }!)
            equal(fresh.commandIDs, [], "\(id.rawValue): Cmd+K, Return must not repeat it")
        }
        let again = PaletteRecents(defaults: scratchDefaults())
        let id = UUID()
        again.noteShown(id); again.noteShown(UUID()); again.noteShown(id)
        equal(again.noteIDs.count, 2, "seen twice, listed once")
        equal(again.noteIDs.first, CommandPalette.noteItemID(id), "at the front")
    }

    suite("palette: a chosen row runs once, however fast it is clicked") {
        var ran = 0
        let model = CommandPaletteModel(items: allCommands { _ in ran += 1 },
                                        recents: PaletteRecents(defaults: scratchDefaults()))
        let row = model.rows[0]
        model.choose(row)?()
        model.choose(row)?()
        equal(ran, 1, "the second click does nothing")
    }

    suite("palette: arrow keys stop at the ends, and typing starts over") {
        let model = CommandPaletteModel(items: allCommands(), recents: PaletteRecents(defaults: scratchDefaults())) { _ in }
        model.moveUp()
        equal(model.selection.index, 0, "Up on the first row stays")
        model.moveDown()
        equal(model.selection.index, 1, "Down moves one")
        model.query = "note"
        equal(model.selection.index, 0, "typing goes back to the best match")
        model.moveToLast()
        equal(model.selectedRow?.item.kind, .newNote, "Cmd+Down reaches New note")
        model.moveDown()
        equal(model.selectedRow?.item.kind, .newNote, "and stops there")
        model.moveToFirst()
        equal(model.selection.index, 0, "Cmd+Up comes back")
    }

    suite("palette: notes") {
        var opened: [UUID] = []
        var tied = Note(text: "# Meeting\n\nwith Priya")
        tied.pin = 3
        let notes = [
            tied, Note(text: "Meeting\n\n  about rent"), Note(text: "  \n"), Note(text: "Alone\nsecond"),
            Note(text: "Deploy", context: NoteContext(kind: .website, value: "github.com", label: "GitHub")),
        ]
        let items = CommandPalette.noteItems(notes) { opened.append($0) }
        equal(items.map(\.title), ["Meeting", "Meeting", "Alone", "Deploy"], "headings lose their hashes, blanks are left out")
        equal(items.map(\.subtitle), ["with Priya", "about rent", nil, "Tied to GitHub"],
              "same-named notes are told apart by their next line")
        equal(items[0].shortcut, "⌘3", "a pinned note shows its key")
        items[1].run()
        equal(opened, [notes[1].id], "opened by identity")
        equal(CommandPalette.noteItems([Note(text: String(repeating: "x", count: 5000))]) { _ in }[0].title.count,
              CommandPalette.titleLength, "a page-long first line is cut")
    }

    suite("palette: extension commands") {
        var ran: [String] = []
        let sort = CommandInfo(name: "sort", aliases: ["az"], extensionName: "Lines", type: "replaceAll", helpText: "Sort lines")
        let bare = CommandInfo(name: "uuid", aliases: [], extensionName: "Ids", type: "insert", helpText: "")
        let items = CommandPalette.extensionItems([sort, bare, sort]) { ran.append($0.name) }
        equal(items.map(\.title), ["::sort", "::uuid"], "one row each, though aliases repeat them")
        equal(items.map(\.subtitle), ["Sort lines", "Ids"], "the help text, or whose it is")
        equal(titles(items, typing: "az"), ["::sort"], "found by alias")
        equal(titles(items, typing: "sort"), ["::sort"], "and without the colons")
        equal(titles(items, typing: "::"), ["::sort", "::uuid"], "the colons alone list them all")
        items[0].run()
        equal(ran, ["sort"], "the shell is told which")
    }
}

private func paletteLabelSuites() {
    suite("palette rows: matched letters are bold and the text is unchanged") {
        func bold(_ string: AttributedString) -> [String] {
            string.runs.filter { $0.inlinePresentationIntent == .stronglyEmphasized }.map { String(string[$0.range].characters) }
        }
        let offsets = PaletteMatch.find(PaletteQuery("app not"), in: PaletteText("Sync to Apple Notes"))!.offsets
        let drawn = PaletteLabel.emphasised("Sync to Apple Notes", offsets)
        equal(String(drawn.characters), "Sync to Apple Notes", "same words")
        equal(bold(drawn), ["App", "Not"], "the typed letters in bold")
        equal(bold(PaletteLabel.emphasised("Notes", [])), [], "no match, nothing bold")

        let long = String(repeating: "lorem ipsum ", count: 12) + "needle"
        let far = PaletteLabel.emphasised(long, PaletteMatch.find(PaletteQuery("needle"), in: PaletteText(long))!.offsets)
        check(String(far.characters).hasPrefix("…"), "a late match is brought forward")
        equal(bold(far), ["needle"], "with the right letters still bold")
    }

    suite("palette rows: VoiceOver hears shortcuts as words") {
        equal(PaletteLabel.inWords("⇧⌘⌫"), "Shift Command Delete", "symbols by name")
        equal(PaletteLabel.inWords("⌥⌘→"), "Option Command Right Arrow", "arrows too")
        equal(PaletteLabel.inWords("⌘N"), "Command N", "letters as they are")
        equal(PaletteLabel.inWords("Pin Note to ⌘1"), "Pin Note to Command 1", "inside a title")
        equal(PaletteLabel.inWords("A → B"), "A → B", "a note's own arrow is left alone")
        let item = CommandPalette.commandItems([.deleteNote: PaletteAction {}])[0]
        equal(PaletteLabel.announcement(item, position: 1, count: 14), "Delete Note, Shift Command Delete, 2 of 14",
              "title, shortcut, place in the list")
        equal(PaletteLabel.spoken(note("Rent")), "Rent, note", "a note says that it is one")
    }

    suite("palette field: which keys go to the list") {
        equal(PaletteKey(command: #selector(NSResponder.moveUp(_:))), .up, "Up")
        equal(PaletteKey(command: #selector(NSResponder.moveDown(_:))), .down, "Down")
        equal(PaletteKey(command: #selector(NSResponder.moveToEndOfDocument(_:))), .last, "Cmd+Down")
        equal(PaletteKey(command: #selector(NSResponder.moveToBeginningOfDocument(_:))), .first, "Cmd+Up")
        equal(PaletteKey(command: #selector(NSResponder.insertNewline(_:))), .run, "Return")
        equal(PaletteKey(command: #selector(NSResponder.cancelOperation(_:))), .close, "Escape")
        equal(PaletteKey(command: #selector(NSResponder.moveLeft(_:))), nil, "Left stays with the caret")
    }
}

private func paletteCatalogueSuites() {
    suite("palette catalogue: every id once, with a title and searchable keywords") {
        equal(PaletteCommand.all.map(\.id.rawValue).sorted(), PaletteCommandID.allCases.map(\.rawValue).sorted(),
              "the table and the ids match one for one")
        equal(Set(PaletteCommand.all.map(\.title)).count, PaletteCommand.all.count, "no two share a title")
        let shortcuts = PaletteCommand.all.compactMap(\.shortcut)
        equal(Set(shortcuts).count, shortcuts.count, "or a shortcut")
        for command in PaletteCommand.all {
            let top = titles(allCommands(), typing: command.title).first
            if top != command.title { equal(top, command.title, "typing a command's own title finds it first") }
        }
    }

    suite("palette catalogue: every settings pane has a command") {
        let panes = SettingsCategory.allCases.map { PaletteCommandID(rawValue: "settings.\($0.rawValue)") }
        check(!panes.contains(nil), "a new pane needs a settings.<pane> command: \(panes)")
    }

    suite("palette catalogue: the drift check notices what it is for") {
        func drift(_ title: String, _ shortcut: String? = nil) -> Int {
            CommandPalette.drift(from: [PaletteMenuEntry(title: title, shortcut: shortcut)]).count
        }
        equal(drift("Frobnicate Note"), 1, "a menu item with no command")
        equal(drift("New Note", "⌥⌘N"), 1, "a shortcut changed in the menu only")
        equal(drift("New Note", "⌘N"), 0, "agreement")
        equal(drift("New Note"), 0, "a context menu shows no shortcuts, which is fine")
        equal(drift("Update Available (v9.9.9)…"), 0, "wording filled in as the menu opens")
        equal(drift("Tie Note to GitHub"), 0, "including the 2.0 items")
        equal(drift("Command Palette…", "⌘K"), 0, "the palette does not list itself")
    }
}

/// Built from the code that builds the shipped menus, AppIntegrations'
/// additions included, so a command added to any of them fails here until the
/// palette has it too.
@MainActor
private func paletteMenuSuites() {
    suite("palette catalogue: agrees with the main, status and context menus") {
        let manager = makeManager(seed: ["one", "two"])
        let name = "jot-palette-menu-tests"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        defer { defaults.removePersistentDomain(forName: name) }
        let integrations = AppIntegrations(
            notesManager: manager, settings: SettingsManager(defaults: defaults),
            showInterface: {}, toggleVisibility: {},
            noteMenuItems: { ["Pinned Notes", "Tie Note"].map { title in
                let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                item.submenu = NSMenu(title: title)
                return item
            } }
        )
        let savedMenu = NSApplication.shared.mainMenu
        let main = makeTestMainMenu()
        NSApp.mainMenu = main
        integrations.install()
        defer {
            NSApp.mainMenu = savedMenu
            NotificationCenter.default.removeObserver(integrations)
            ChecklistTextView.didWritePasteboard = nil
            ChecklistTextView.escapeInterceptor = nil
        }

        let noop = #selector(MainMenuTestTarget.noop)
        let status = MainMenu.buildStatusMenu(
            target: MainMenuTestTarget.shared, isInterfaceVisible: true, updateTitle: "Check for Updates…",
            toggleAction: noop, newNoteAction: noop, deleteNoteAction: noop, updateAction: noop,
            preferencesAction: noop, quitAction: noop
        )
        integrations.statusMenuItems().forEach(status.addItem)
        let context = NSMenu()
        EditorContextMenu.isAvailable = nil
        EditorContextMenu.append(to: context, for: makeTextView("hello"))
        let trash = NSMenu(title: "Recently Deleted")
        manager.deleteNote(at: 0)
        integrations.menuNeedsUpdate(trash)
        let emptyTrash = trash.items.last.map { [PaletteMenuEntry(title: $0.title, shortcut: nil)] } ?? []
        equal(emptyTrash.first?.title, "Empty Recently Deleted…", "the submenu's one fixed command")

        let entries = [main, status, context].flatMap(PaletteMenuEntry.entries(in:)) + emptyTrash
        check(entries.count > 50, "the menus were read (\(entries.count) items)")
        check(entries.contains(PaletteMenuEntry(title: "Collect Clipboard", shortcut: "⇧⌘K")), "with AppIntegrations' items")
        equal(CommandPalette.drift(from: entries), [], "nothing in a menu is missing here or has another shortcut")

        // Reachable from the header or Settings today, or new in 2.0. Taking
        // one off this list once it is in a menu is optional.
        let notInMenus = Set(PaletteCommandID.allCases.filter { id in
            id.rawValue.hasPrefix("note.tie.") || id.rawValue.hasPrefix("note.pin.")
                || (id.rawValue.hasPrefix("settings.") && id != .settings)
        } + [.todaysNote, .copyNote, .shareNote, .renameFile, .moveNotesFolder, .untieNote, .unpinNote])
        equal(CommandPalette.commandsMissing(from: entries).filter { !notInMenus.contains($0) }, [],
              "and nothing here has gone from the menus")
    }
}

@MainActor
private func paletteFocusSuites() {
    suite("palette focus: the keyboard goes back to what had it, before the command runs") {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
                              styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        let first = makeTextView("first card"), second = makeTextView("second card")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 100, height: 20))
        let findField = NSTextField(frame: NSRect(x: 0, y: 30, width: 100, height: 20))
        [first, second, field, findField].forEach(content.addSubview)
        window.contentView = content

        window.makeFirstResponder(second)
        let focus = PaletteFocus()
        focus.take(for: field, in: window)
        check(window.firstResponder !== second, "the field has it while open")
        focus.giveBack()
        check(window.firstResponder === second, "the same Screen Edge card gets it back, not the first one")

        window.makeFirstResponder(first)
        focus.giveBack()
        check(window.firstResponder === first, "giving back twice does not take it from anyone")

        window.makeFirstResponder(findField)
        focus.take(for: field, in: window)
        focus.giveBack()
        check(findField.currentEditor() != nil, "a text field, such as the find bar's, gets it back as a field")

        window.makeFirstResponder(nil)
        focus.take(for: field, in: window)
        focus.giveBack()
        check(window.firstResponder === first, "nothing had it: the editor does")

        window.makeFirstResponder(second)
        focus.take(for: field, in: window)
        window.makeFirstResponder(findField)
        focus.giveBackIfUnclaimed()
        check(findField.currentEditor() != nil, "taken down late, it leaves a new owner alone")
    }
}

private func palettePerformanceSuite() {
    suite("palette: quick with 2,000 notes") {
        let words = ["budget", "Groceries", "meeting", "Düsseldorf", "draft", "review", "notes", "plan", "trip", "invoice"]
        let notes = (0..<2000).map { index in
            Note(text: "\(words[index % 10]) \(words[(index / 10) % 10]) for \(words[(index / 100) % 10]) \(index)\nbody")
        }
        func milliseconds(_ body: () -> Void) -> Double {
            let start = DispatchTime.now().uptimeNanoseconds
            body()
            return Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        }
        var model: CommandPaletteModel!
        let opening = milliseconds {
            model = CommandPaletteModel(items: allCommands() + CommandPalette.noteItems(notes) { _ in },
                                        recents: PaletteRecents(defaults: scratchDefaults())) { _ in }
        }
        var slowest = 0.0
        for text in ["m", "me", "mee", "meeting", "meeting not", "dsldrf", "zzzz", "for 1999", "n"] {
            slowest = max(slowest, milliseconds { model.query = text })
        }
        print(String(format: "         opening %.1f ms, slowest keystroke %.1f ms (unoptimised build)", opening, slowest))
        // Loose on purpose: this build is unoptimised and shares the machine.
        // It is here to catch something going quadratic.
        check(slowest < 400, "a keystroke stays far from noticeable even unoptimised")
    }
}
