import Foundation

// Every command Jot has, as data. The menus are still built in MainMenu,
// EditorContextMenu and AppIntegrations; `drift` compares them with this list
// so that a command added there and forgotten here fails the tests.

/// Raw values are stored in recents. Renaming a case is free; changing its
/// raw value forgets that command's place in the user's recents.
enum PaletteCommandID: String, CaseIterable {
    // Notes
    case newNote = "note.new"
    case todaysNote = "note.today"
    case nextNote = "note.next"
    case previousNote = "note.previous"
    case moveNoteUp = "note.moveUp"
    case moveNoteDown = "note.moveDown"
    case deleteNote = "note.delete"
    case copyNote = "note.copy"
    case shareNote = "note.share"
    case renameFile = "note.renameFile"
    case exportNote = "note.export"
    case exportAllNotes = "notes.exportAll"
    case moveNotesFolder = "notes.moveFolder"
    case recentlyDeleted = "notes.recentlyDeleted"
    case emptyRecentlyDeleted = "notes.emptyRecentlyDeleted"
    case restoreBackup = "notes.restoreBackup"

    // What a note belongs to
    case tieToApp = "note.tie.app"
    case tieToWebsite = "note.tie.website"
    case tieToFolder = "note.tie.folder"
    case untieNote = "note.untie"
    case pin1 = "note.pin.1"
    case pin2 = "note.pin.2"
    case pin3 = "note.pin.3"
    case pin4 = "note.pin.4"
    case pin5 = "note.pin.5"
    case pin6 = "note.pin.6"
    case pin7 = "note.pin.7"
    case pin8 = "note.pin.8"
    case pin9 = "note.pin.9"
    case unpinNote = "note.unpin"

    // Editing
    case undo = "edit.undo"
    case redo = "edit.redo"
    case cut = "edit.cut"
    case copy = "edit.copy"
    case paste = "edit.paste"
    case selectAll = "edit.selectAll"
    case collectClipboard = "edit.collectClipboard"
    case runLineCommand = "edit.runLineCommand"

    // Lines
    case duplicateLine = "lines.duplicate"
    case moveLineUp = "lines.moveUp"
    case moveLineDown = "lines.moveDown"
    case sortLinesAscending = "lines.sortAscending"
    case sortLinesDescending = "lines.sortDescending"
    case removeDuplicateLines = "lines.removeDuplicates"
    case removeBlankLines = "lines.removeBlank"
    case trimSpaces = "lines.trimSpaces"
    case joinLines = "lines.join"
    case uppercase = "lines.uppercase"
    case lowercase = "lines.lowercase"
    case titleCase = "lines.titleCase"

    // Finding
    case find = "find.show"
    case findNext = "find.next"
    case findPrevious = "find.previous"
    case useSelectionForFind = "find.useSelection"
    case searchAllNotes = "find.allNotes"

    // Formatting
    case toggleChecklist = "format.checklist"
    case toggleHighlight = "format.highlight"
    case bold = "format.bold"
    case italic = "format.italic"
    case biggerText = "format.bigger"
    case smallerText = "format.smaller"
    case actualTextSize = "format.actualSize"
    case extractText = "format.extractText"

    // Window
    case toggleChrome = "view.headerAndFooter"
    case fullScreen = "view.fullScreen"
    case minimize = "window.minimize"
    case zoom = "window.zoom"
    case closeWindow = "window.close"
    case bringAllToFront = "window.bringAllToFront"

    // Settings
    case settings = "settings.open"
    case generalSettings = "settings.general"
    case appearanceSettings = "settings.appearance"
    case typographySettings = "settings.typography"
    case notesAndTimersSettings = "settings.notesAndTimers"
    case shortcutsSettings = "settings.shortcuts"
    case privacySettings = "settings.privacy"
    case openExtensionsFolder = "settings.extensionsFolder"

    // Jot itself
    case syncAppleNotes = "app.syncAppleNotes"
    case checkForUpdates = "app.checkForUpdates"
    case help = "app.help"
    case about = "app.about"
    case hideJot = "app.hide"
    case hideOthers = "app.hideOthers"
    case showAll = "app.showAll"
    case quit = "app.quit"

    /// The command that pins to `number`, 1 to 9.
    static func pin(_ number: Int) -> PaletteCommandID? {
        PaletteCommandID(rawValue: "note.pin.\(number)")
    }
}

/// One command, apart from the closure that runs it.
struct PaletteCommand {
    let id: PaletteCommandID
    let title: String
    let shortcut: String?
    let keywords: [String]
    /// What the menus call it, where that is not `title`. "Font › Bigger" is
    /// clear in a menu and not in a flat list. A trailing * stands for
    /// wording filled in as the menu opens.
    let menuTitles: [String]
    /// False for commands that must not be one Return away in an untouched
    /// palette just because they were used last.
    let isRemembered: Bool

    init(
        _ id: PaletteCommandID, _ title: String, _ shortcut: String? = nil, _ keywords: [String] = [],
        menuTitles: [String]? = nil, isRemembered: Bool = true
    ) {
        self.id = id
        self.title = title
        self.shortcut = shortcut
        self.keywords = keywords
        self.menuTitles = menuTitles ?? [title]
        self.isRemembered = isRemembered
    }

    static let all: [PaletteCommand] = [
        // Notes
        .init(.newNote, "New Note", "⌘N", ["create", "add", "blank"]),
        .init(.todaysNote, "Today's Note", nil, ["daily", "journal", "diary", "date"]),
        .init(.nextNote, "Next Note", "⌥⌘→", ["forward", "right", "switch"]),
        .init(.previousNote, "Previous Note", "⌥⌘←", ["back", "left", "switch"]),
        .init(.moveNoteUp, "Move Note Up", "⌥⌘↑", ["reorder", "order", "sort"]),
        .init(.moveNoteDown, "Move Note Down", "⌥⌘↓", ["reorder", "order", "sort"]),
        .init(.deleteNote, "Delete Note", "⇧⌘⌫", ["remove", "trash", "bin"], isRemembered: false),
        .init(.copyNote, "Copy Whole Note", nil, ["clipboard", "text", "everything"]),
        .init(.shareNote, "Share Note…", nil, ["send", "airdrop", "messages", "mail"]),
        .init(.renameFile, "Rename File to Match Title", nil, ["filename", "markdown", "md"]),
        .init(.exportNote, "Export Note as Markdown…", nil, ["save", "file", "md", "download"]),
        .init(.exportAllNotes, "Export All Notes as Markdown…", nil, ["save", "files", "md", "backup", "download"]),
        .init(.moveNotesFolder, "Move Notes Folder…", nil,
              ["storage", "location", "files", "icloud", "obsidian", "change", "choose"]),
        .init(.recentlyDeleted, "Recently Deleted", nil, ["trash", "restore", "recover", "undelete", "bin"]),
        .init(.emptyRecentlyDeleted, "Empty Recently Deleted…", nil, ["trash", "erase", "permanently", "bin"],
              isRemembered: false),
        .init(.restoreBackup, "Restore from Backup", nil, ["recover", "backups", "history", "version"]),

        // What a note belongs to
        .init(.tieToApp, "Tie Note to Current App", nil, ["link", "attach", "context", "application"],
              menuTitles: ["Tie Note to *"]),
        .init(.tieToWebsite, "Tie Note to Current Website", nil,
              ["link", "attach", "context", "browser", "page", "url", "safari", "chrome"],
              menuTitles: ["Tie Note to *"]),
        .init(.tieToFolder, "Tie Note to Current Folder", nil,
              ["link", "attach", "context", "finder", "directory", "project"],
              menuTitles: ["Tie Note to *"]),
        .init(.untieNote, "Untie Note", nil, ["unlink", "detach", "context", "app", "website", "folder"],
              menuTitles: ["Untie Note", "Untie Note from *"]),
    ] + (1...9).map { number in
        .init(PaletteCommandID.pin(number)!, "Pin Note to ⌘\(number)", nil,
              ["favourite", "favorite", "slot", "number", "command", "shortcut"])
    } + [
        .init(.unpinNote, "Unpin Note", nil, ["favourite", "favorite", "slot", "remove"]),

        // Editing
        .init(.undo, "Undo", "⌘Z", ["revert"], menuTitles: ["Undo", "Undo *"]),
        .init(.redo, "Redo", "⇧⌘Z", ["again"], menuTitles: ["Redo", "Redo *"]),
        .init(.cut, "Cut", "⌘X"),
        .init(.copy, "Copy", "⌘C", ["clipboard"]),
        .init(.paste, "Paste", "⌘V", ["clipboard", "insert"]),
        .init(.selectAll, "Select All", "⌘A"),
        .init(.collectClipboard, "Collect Clipboard", "⇧⌘K", ["copy", "capture", "gather", "append", "watch"],
              menuTitles: ["Collect Clipboard", "Stop Collecting Clipboard"]),
        .init(.runLineCommand, "Run Command on Line", "⌘↩", ["extension", "script", "execute"]),

        // Lines
        .init(.duplicateLine, "Duplicate Line", "⌘D", ["copy", "repeat", "clone", "selection"]),
        .init(.moveLineUp, "Move Line Up", "⌃⌘↑", ["reorder", "item", "swap"]),
        .init(.moveLineDown, "Move Line Down", "⌃⌘↓", ["reorder", "item", "swap"]),
        .init(.sortLinesAscending, "Sort Lines A to Z", nil, ["order", "alphabetical", "ascending", "list", "arrange"]),
        .init(.sortLinesDescending, "Sort Lines Z to A", nil, ["order", "alphabetical", "descending", "reverse", "list", "arrange"]),
        .init(.removeDuplicateLines, "Remove Duplicate Lines", nil, ["delete", "unique", "dedupe", "repeated", "clean"]),
        .init(.removeBlankLines, "Remove Blank Lines", nil, ["delete", "empty", "clean"]),
        .init(.trimSpaces, "Trim Spaces", nil, ["whitespace", "strip", "leading", "trailing", "clean", "lines"]),
        .init(.joinLines, "Join Lines", nil, ["merge", "combine", "one"]),
        .init(.uppercase, "UPPERCASE", nil, ["change", "case", "capitals", "capitalise", "capitalize", "letters"]),
        .init(.lowercase, "lowercase", nil, ["change", "case", "small", "letters"]),
        .init(.titleCase, "Title Case", nil, ["change", "case", "capitals", "capitalise", "capitalize", "letters"]),

        // Finding
        .init(.find, "Find in Note…", "⌘F", ["search"], menuTitles: ["Find…"]),
        .init(.findNext, "Find Next", "⌘G", ["search"]),
        .init(.findPrevious, "Find Previous", "⇧⌘G", ["search"]),
        .init(.useSelectionForFind, "Use Selection for Find", "⌘E", ["search"]),
        .init(.searchAllNotes, "Search All Notes…", "⇧⌘F", ["find", "global", "everywhere"]),

        // Formatting
        .init(.toggleChecklist, "Toggle Checklist", "⌘L", ["checkbox", "todo", "task", "tick", "list"]),
        .init(.toggleHighlight, "Toggle Highlight", "⇧⌘H", ["marker", "colour", "color"]),
        .init(.bold, "Bold", "⌘B", ["strong", "format", "font"]),
        .init(.italic, "Italic", "⌘I", ["emphasis", "format", "font"]),
        .init(.biggerText, "Bigger Text", "⌘+", ["font", "size", "larger", "increase", "zoom"], menuTitles: ["Bigger"]),
        .init(.smallerText, "Smaller Text", "⌘-", ["font", "size", "decrease", "zoom"], menuTitles: ["Smaller"]),
        .init(.actualTextSize, "Actual Text Size", "⌘0", ["font", "reset", "default", "zoom"], menuTitles: ["Actual Size"]),
        .init(.extractText, "Extract Text from Image", "⇧⌘V",
              ["ocr", "read", "recognise", "recognize", "scan", "clipboard", "screenshot", "paste"]),

        // Window
        .init(.toggleChrome, "Show or Hide Header & Footer", "⌘/",
              ["toolbar", "focus", "distraction", "chrome", "clean", "toggle"],
              menuTitles: ["Hide Header & Footer", "Show Header & Footer"]),
        .init(.fullScreen, "Enter Full Screen", "⌃⌘F", ["fullscreen", "maximise", "maximize", "exit"],
              menuTitles: ["Enter Full Screen", "Exit Full Screen"]),
        .init(.minimize, "Minimize Window", "⌘M", ["minimise", "dock"], menuTitles: ["Minimize"]),
        .init(.zoom, "Zoom Window", nil, ["maximise", "maximize", "resize"], menuTitles: ["Zoom"]),
        .init(.closeWindow, "Close Window", "⌘W", ["hide", "dismiss"], menuTitles: ["Close"]),
        .init(.bringAllToFront, "Bring All to Front", nil, ["windows"]),

        // Settings
        .init(.settings, "Settings…", "⌘,", ["preferences", "options", "configure"]),
        .init(.generalSettings, "General Settings", nil,
              ["preferences", "display", "mode", "floating", "dropdown", "dock", "edge", "sidebar", "hotkey", "launch", "login"]),
        .init(.appearanceSettings, "Appearance Settings", nil,
              ["preferences", "dark", "light", "theme", "paper", "tint", "glass", "frosted", "cream", "colour", "color",
               "translucent", "background"]),
        .init(.typographySettings, "Typography Settings", nil,
              ["preferences", "font", "size", "line", "letter", "spacing", "text"]),
        .init(.notesAndTimersSettings, "Notes & Timers Settings", nil,
              ["preferences", "keyword", "pomodoro", "reminder", "celebration", "confetti", "sound", "code", "list"]),
        .init(.shortcutsSettings, "Shortcuts Settings", nil, ["preferences", "keyboard", "hotkey", "keys", "keybindings"]),
        .init(.privacySettings, "Privacy & Sync Settings", nil,
              ["preferences", "currency", "rates", "network", "updates", "extensions", "apple"]),
        .init(.openExtensionsFolder, "Open Extensions Folder", nil, ["scripts", "plugins", "commands", "finder"]),

        // Jot itself
        .init(.syncAppleNotes, "Sync to Apple Notes", nil, ["icloud", "iphone"]),
        .init(.checkForUpdates, "Check for Updates…", nil, ["upgrade", "version", "install"],
              menuTitles: ["Check for Updates…", "Update Available *", "Updating…"]),
        .init(.help, "Jot Help", "⌘?", ["manual", "readme", "documentation", "guide", "support"]),
        .init(.about, "About Jot", nil, ["version"]),
        .init(.hideJot, "Hide Jot", "⌘H", ["dismiss"], menuTitles: ["Hide Jot", "Show Jot"]),
        .init(.hideOthers, "Hide Others", "⌥⌘H", ["apps", "windows"]),
        .init(.showAll, "Show All", nil, ["apps", "windows", "unhide"]),
        .init(.quit, "Quit Jot", "⌘Q", ["exit", "close"], isRemembered: false),
    ]
}

// MARK: - Keeping the menus and the catalogue together

/// A menu item reduced to what the catalogue has to agree with. Read from
/// real menus by `PaletteMenuEntry.entries(in:)` in CommandPaletteView.swift.
struct PaletteMenuEntry: Equatable {
    let title: String
    /// As drawn, "⇧⌘F"; nil when the menu shows none.
    let shortcut: String?
}

extension CommandPalette {
    /// Menu items that have no place in the palette, with the reason.
    static let menuOnly: [String: String] = [
        "Command Palette…": "it is what is open",
        "Pinned Notes": "a submenu: the palette lists the notes and has a command for each number",
        "Tie Note": "a submenu: each tie in it is a command of its own",
    ]

    /// One sentence for each way the menus and the catalogue disagree: a menu
    /// item with no command, or a different shortcut. Empty when they match.
    static func drift(from entries: [PaletteMenuEntry]) -> [String] {
        entries.compactMap { entry in
            guard menuOnly[entry.title] == nil else { return nil }
            let commands = PaletteCommand.all.filter { $0.isCalled(entry.title) }
            guard !commands.isEmpty else {
                return "\"\(entry.title)\" is in a menu but not in PaletteCommand.all"
            }
            guard let shown = entry.shortcut, !commands.contains(where: { $0.shortcut == shown }) else { return nil }
            return "\"\(entry.title)\" is \(shown) in the menu and \(commands[0].shortcut ?? "nothing") in PaletteCommand.all"
        }
    }

    /// The other direction: commands none of these menus has. New commands
    /// may rightly be here; an old one means a menu item was removed or
    /// reworded.
    static func commandsMissing(from entries: [PaletteMenuEntry]) -> [PaletteCommandID] {
        PaletteCommand.all.filter { command in !entries.contains { command.isCalled($0.title) } }.map(\.id)
    }
}

extension PaletteCommand {
    func isCalled(_ menuTitle: String) -> Bool {
        menuTitles.contains { name in
            name.hasSuffix("*") ? menuTitle.hasPrefix(name.dropLast()) : name == menuTitle
        }
    }
}
