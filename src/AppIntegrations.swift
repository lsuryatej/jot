import AppKit
import Combine

/// The app-side wiring for Recently Deleted, Collect Clipboard, `jot://` URLs,
/// Markdown export and command extensions.
///
/// Each of those has its logic in its own AppKit-free file with its own tests
/// (`Trash`, `ClipboardCollector`, `URLCommand`, `NoteExporter`,
/// `ExtensionHost`). What is left here is the part that needs a running app:
/// menus, panels, the pasteboard timer and the URL handler. Kept out of
/// `Jot.swift` so the app delegate doesn't grow another five concerns.
final class AppIntegrations: NSObject, NSMenuDelegate {
    private let notesManager: NotesManager
    private let settings: SettingsManager
    private let showInterface: () -> Void
    private let toggleVisibility: () -> Void
    private let openTodaysNote: () -> Void
    private let noteMenuItems: () -> [NSMenuItem]

    private let collector = ClipboardCollector(source: SystemPasteboard())
    /// The note Collect Clipboard writes into, fixed when it starts. Switching
    /// notes mid-collection must not scatter copies across whatever note
    /// happens to be on screen.
    private var collectingNoteID: UUID?

    private lazy var extensionHost: ExtensionHost = {
        let host = ExtensionHost(directory: Self.extensionsDirectory)
        host.log = { NSLog("Jot extension: %@", $0) }
        return host
    }()
    private var extensionsLoaded = false

    private var cancellables: Set<AnyCancellable> = []
    private let recentlyDeletedMenu = NSMenu(title: "Recently Deleted")
    private let backupsMenu = NSMenu(title: "Restore from Backup")

    static var extensionsDirectory: URL {
        NoteStore.defaultFileURL().deletingLastPathComponent()
            .appendingPathComponent("Extensions", isDirectory: true)
    }

    init(
        notesManager: NotesManager,
        settings: SettingsManager,
        showInterface: @escaping () -> Void,
        toggleVisibility: @escaping () -> Void,
        openTodaysNote: @escaping () -> Void = {},
        noteMenuItems: @escaping () -> [NSMenuItem] = { [] }
    ) {
        self.notesManager = notesManager
        self.settings = settings
        self.showInterface = showInterface
        self.toggleVisibility = toggleVisibility
        self.openTodaysNote = openTodaysNote
        self.noteMenuItems = noteMenuItems
        super.init()
    }

    /// Called once, after the main menu exists.
    func install() {
        notesManager.trashRetention = settings.trashRetention
        settings.$trashRetention
            .dropFirst()
            .sink { [weak self] in self?.notesManager.trashRetention = $0 }
            .store(in: &cancellables)
        settings.$extensionsEnabled
            .dropFirst()
            .sink { [weak self] _ in self?.extensionsLoaded = false }
            .store(in: &cancellables)

        collector.onCollect = { [weak self] item in self?.collect(item) }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didDeactivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let id = app?.bundleIdentifier
            self?.collector.appDidDeactivate(bundleID: id)
        }

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(toggleClipboardCollection(_:)), name: .jotToggleClipboardCollection, object: nil)
        center.addObserver(self, selector: #selector(stopClipboardCollectionNotification(_:)), name: .jotStopClipboardCollection, object: nil)
        center.addObserver(self, selector: #selector(runExtensionCommand(_:)), name: .jotRunExtensionCommand, object: nil)
        center.addObserver(self, selector: #selector(openExtensionsFolder(_:)), name: .jotOpenExtensionsFolder, object: nil)

        ChecklistTextView.didWritePasteboard = { [weak self] pasteboard in
            guard pasteboard == NSPasteboard.general else { return }
            self?.collector.noteOwnWrite(changeCount: pasteboard.changeCount)
        }
        ChecklistTextView.escapeInterceptor = { [weak self] in
            guard let self, self.collector.isRunning else { return false }
            self.stopClipboardCollection()
            return true
        }

        installMenuItems()
    }

    func applicationWillTerminate() {
        stopClipboardCollection()
    }

    // MARK: - Menus

    private func installMenuItems() {
        guard let mainMenu = NSApp.mainMenu else { return }
        if let file = mainMenu.items.first(where: { $0.submenu?.title == "File" })?.submenu {
            // Above the trailing "Close": separator, export pair, separator,
            // Recently Deleted.
            let insertAt = max(0, file.items.count - 1)
            var items: [NSMenuItem] = [.separator()]
            items.append(NSMenuItem(title: "Today's Note", action: #selector(openToday(_:)), keyEquivalent: ""))
            items += noteMenuItems() + [.separator()]
            let exportOne = NSMenuItem(title: "Export Note as Markdown…", action: #selector(exportCurrentNote(_:)), keyEquivalent: "")
            let exportAll = NSMenuItem(title: "Export All Notes as Markdown…", action: #selector(exportAllNotes(_:)), keyEquivalent: "")
            items += [exportOne, exportAll, .separator()]
            let deleted = NSMenuItem(title: "Recently Deleted", action: nil, keyEquivalent: "")
            recentlyDeletedMenu.delegate = self
            deleted.submenu = recentlyDeletedMenu
            items.append(deleted)
            let backups = NSMenuItem(title: "Restore from Backup", action: nil, keyEquivalent: "")
            backupsMenu.delegate = self
            backups.submenu = backupsMenu
            items.append(backups)
            for (offset, item) in items.enumerated() {
                if item.action != nil { item.target = self }
                file.insertItem(item, at: insertAt + offset)
            }
        }
        if let edit = mainMenu.items.first(where: { $0.submenu?.title == "Edit" })?.submenu {
            edit.addItem(.separator())
            let collect = NSMenuItem(title: "Collect Clipboard", action: #selector(toggleClipboardCollection(_:)), keyEquivalent: "k")
            collect.keyEquivalentModifierMask = [.command, .shift]
            collect.target = self
            edit.addItem(collect)
            let run = NSMenuItem(title: "Run Command on Line", action: #selector(runExtensionCommandFromMenu(_:)), keyEquivalent: "\r")
            run.target = self
            edit.addItem(run)
        }
    }

    @objc private func openToday(_ sender: Any?) { openTodaysNote() }

    /// Rebuilt every time it opens, so it always reflects the trash as it is.
    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === backupsMenu || menu.title == backupsMenu.title { rebuildBackupsMenu(menu); return }
        guard menu === recentlyDeletedMenu || menu.title == recentlyDeletedMenu.title else { return }
        menu.removeAllItems()
        let items = notesManager.trashedNotes
        if items.isEmpty {
            let empty = NSMenuItem(title: "No Recently Deleted Notes", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
            return
        }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        for trashed in items.prefix(15) {
            let title = String(trashed.note.title.prefix(48))
            let when = formatter.localizedString(for: trashed.deletedAt, relativeTo: Date())
            let item = NSMenuItem(title: "\(title) — \(when)", action: #selector(restoreTrashed(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = trashed.id
            item.toolTip = "Restore this note"
            menu.addItem(item)
        }
        if items.count > 15 {
            let more = NSMenuItem(title: "\(items.count - 15) more…", action: nil, keyEquivalent: "")
            more.isEnabled = false
            menu.addItem(more)
        }
        menu.addItem(.separator())
        let emptyItem = NSMenuItem(title: "Empty Recently Deleted…", action: #selector(emptyTrash(_:)), keyEquivalent: "")
        emptyItem.target = self
        menu.addItem(emptyItem)
    }

    private func rebuildBackupsMenu(_ backupsMenu: NSMenu) {
        backupsMenu.removeAllItems()
        let backups = notesManager.availableBackups()
        guard !backups.isEmpty else {
            let none = NSMenuItem(title: "No Backups Yet", action: nil, keyEquivalent: "")
            none.isEnabled = false
            backupsMenu.addItem(none)
            return
        }
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        for backup in backups.prefix(15) {
            let count = "\(backup.noteCount) note\(backup.noteCount == 1 ? "" : "s")"
            let title = backup.isPreRestore
                ? "\(formatter.string(from: backup.date)) — before a restore, \(count)"
                : "\(formatter.string(from: backup.date)) — \(count)"
            let item = NSMenuItem(title: title, action: #selector(restoreBackup(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = backup.url
            backupsMenu.addItem(item)
        }
    }

    @objc private func restoreBackup(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL,
              let backup = notesManager.availableBackups().first(where: { $0.url == url })
        else { return }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Restore notes from this backup?"
        alert.informativeText = "All current notes are replaced by the \(backup.noteCount) in this backup. Your current notes are saved first and appear in this menu as \"before a restore\", so you can switch back. Recently Deleted is not affected."
        alert.addButton(withTitle: "Restore")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        if notesManager.restoreBackup(backup) {
            showInterface()
            toast("Restored \(backup.noteCount) note\(backup.noteCount == 1 ? "" : "s") from backup")
        } else {
            toast("That backup couldn't be read")
        }
    }

    @objc private func restoreTrashed(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        if notesManager.restoreTrashed(id: id) {
            showInterface()
            toast("Note restored")
        }
    }

    @objc private func emptyTrash(_ sender: Any?) {
        let count = notesManager.trashedNotes.count
        guard count > 0 else { return }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Empty Recently Deleted?"
        alert.informativeText = "\(count) note\(count == 1 ? "" : "s") will be deleted permanently. Older copies may still exist in the Backups folder."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Empty")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn {
            notesManager.emptyTrash()
        }
    }

    /// The same commands for the menu-bar icon's menu. Jot only has a menu
    /// bar of its own in Dock mode; in every other mode it is a menu-bar-only
    /// app, so the File and Edit additions above are never on screen and
    /// this is the one place these commands can be reached with the mouse.
    func statusMenuItems() -> [NSMenuItem] {
        func item(_ title: String, _ action: Selector, _ key: String = "", _ mask: NSEvent.ModifierFlags = [.command]) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = mask
            item.target = self
            return item
        }
        func submenu(_ title: String) -> NSMenuItem {
            let menu = NSMenu(title: title)
            menu.delegate = self
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.submenu = menu
            return item
        }
        return [item("Today's Note", #selector(openToday(_:)))] + noteMenuItems() + [
            .separator(),
            item(collector.isRunning ? "Stop Collecting Clipboard" : "Collect Clipboard",
                 #selector(toggleClipboardCollection(_:)), "k", [.command, .shift]),
            .separator(),
            item("Export Note as Markdown…", #selector(exportCurrentNote(_:))),
            item("Export All Notes as Markdown…", #selector(exportAllNotes(_:))),
            .separator(),
            submenu(recentlyDeletedMenu.title),
            submenu(backupsMenu.title),
        ]
    }

    // MARK: - Command palette

    /// What the menu bar's own items do not already cover. The two lists open
    /// as the menus they are elsewhere, which keeps their confirmations.
    func addPaletteActions(to actions: inout [PaletteCommandID: PaletteAction], over view: NSView?) {
        func popUp(_ menu: NSMenu) {
            guard let view else { return }
            let top = view.isFlipped ? view.bounds.minY + 60 : view.bounds.maxY - 60
            menu.popUp(positioning: nil, at: NSPoint(x: view.bounds.minX + 20, y: top), in: view)
        }
        let trashed = notesManager.trashedNotes.count
        actions[.recentlyDeleted] = PaletteAction(isAvailable: trashed > 0) { [recentlyDeletedMenu] in popUp(recentlyDeletedMenu) }
        actions[.emptyRecentlyDeleted] = PaletteAction(isAvailable: trashed > 0) { [weak self] in self?.emptyTrash(nil) }
        actions[.restoreBackup] = PaletteAction { [backupsMenu] in popUp(backupsMenu) }
        actions[.openExtensionsFolder] = PaletteAction(isAvailable: settings.extensionsEnabled) {
            NotificationCenter.default.post(name: .jotOpenExtensionsFolder, object: nil)
        }
        if collector.isRunning { actions[.collectClipboard]?.title = "Stop Collecting Clipboard" }
    }

    func extensionCommands() -> [CommandInfo] {
        guard settings.extensionsEnabled else { return [] }
        loadExtensionsIfNeeded()
        return Array(extensionHost.commands.values)
    }

    private func loadExtensionsIfNeeded() {
        guard !extensionsLoaded else { return }
        extensionHost.reload().forEach { NSLog("Jot extension: %@", $0) }
        extensionsLoaded = true
    }

    // MARK: - Collect Clipboard

    @objc func toggleClipboardCollection(_ sender: Any?) {
        collector.isRunning ? stopClipboardCollection() : startClipboardCollection()
    }

    @objc private func stopClipboardCollectionNotification(_ note: Notification) {
        stopClipboardCollection()
    }

    private func startClipboardCollection() {
        guard notesManager.notes.indices.contains(notesManager.currentIndex) else { return }
        collectingNoteID = notesManager.notes[notesManager.currentIndex].id
        collector.start()
        notesManager.clipboardCollectionCount = 0
        toast("Collecting clipboard — copy anything, Esc to stop")
    }

    private func stopClipboardCollection() {
        guard collector.isRunning else { return }
        collector.stop()
        collectingNoteID = nil
        notesManager.clipboardCollectionCount = nil
        toast("Stopped collecting clipboard")
    }

    private func collect(_ item: String) {
        // Copies made inside Jot never get here: the editor reports each of
        // its pasteboard writes (`ChecklistTextView.didWritePasteboard`) and
        // the collector skips those changeCounts. Checking the frontmost app
        // instead was tried and dropped external writes (scripts, Universal
        // Clipboard) whenever Jot happened to be active.
        guard let id = collectingNoteID, notesManager.append(item, toNoteWithID: id) else {
            // The target note was deleted while collecting.
            stopClipboardCollection()
            return
        }
        notesManager.clipboardCollectionCount = collector.collectedCount
    }

    // MARK: - jot:// URLs

    func handle(_ url: URL) {
        guard let parsed = URLCommand.parse(url) else {
            NSLog("Jot: ignored unsupported URL %@", url.absoluteString)
            return
        }
        switch parsed.command {
        case .new(let text):
            notesManager.appendNote()
            if let text { notesManager.currentText = text }
            notesManager.flush()
            showInterface()
        case .append(let text):
            guard notesManager.notes.indices.contains(notesManager.currentIndex) else { return }
            notesManager.append(text, toNoteWithID: notesManager.notes[notesManager.currentIndex].id)
            notesManager.flush()
            showInterface()
        case .show:
            showInterface()
        case .toggle:
            toggleVisibility()
        case .today(let text):
            // Written before it is shown: opening the note is enough to make
            // it, and what the link carries belongs in it from the start.
            let id = notesManager.openDailyNote()
            if let text { notesManager.append(text, toNoteWithID: id) }
            notesManager.flush()
            openTodaysNote()
        case .search(let query):
            showInterface()
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .jotRequestGlobalSearch, object: query)
            }
        case .open(let index):
            guard notesManager.notes.indices.contains(index - 1) else { return }
            notesManager.currentIndex = index - 1
            showInterface()
        }
        if let callback = parsed.successCallback {
            NSWorkspace.shared.open(callback)
        }
    }

    // MARK: - Export

    @objc private func exportCurrentNote(_ sender: Any?) {
        guard notesManager.notes.indices.contains(notesManager.currentIndex) else { return }
        export([notesManager.notes[notesManager.currentIndex]], prompt: "Export Note")
    }

    @objc private func exportAllNotes(_ sender: Any?) {
        export(notesManager.notes, prompt: "Export All Notes")
    }

    /// A folder, not a file, either way: the images a note shows have to go
    /// somewhere beside it for the Markdown to keep working.
    private func export(_ notes: [Note], prompt: String) {
        notesManager.flush()
        guard notes.contains(where: { !$0.isBlank }) else {
            toast("Nothing to export — the note is empty")
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = prompt
        panel.message = "Choose a folder. Each note becomes a .md file; images go in an Attachments folder beside them. Nothing there is overwritten."
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        do {
            let summary = try NoteExporter.export(
                notes: notes,
                attachmentsDirectory: Attachments.directoryURL(),
                to: destination
            )
            var message = "Exported \(summary.filesWritten.count) note\(summary.filesWritten.count == 1 ? "" : "s")"
            if !summary.missingAttachments.isEmpty {
                message += " (\(summary.missingAttachments.count) image\(summary.missingAttachments.count == 1 ? "" : "s") missing)"
            }
            toast(message)
            NSWorkspace.shared.activateFileViewerSelecting([destination])
        } catch {
            let alert = NSAlert(error: error)
            alert.runModal()
        }
    }

    // MARK: - Command extensions

    @objc private func runExtensionCommandFromMenu(_ sender: Any?) {
        NotificationCenter.default.post(name: .jotRunExtensionCommand, object: nil)
    }

    @objc private func runExtensionCommand(_ note: Notification) {
        guard let textView = (note.object as? ChecklistTextView)
                ?? (NSApp.keyWindow?.firstResponder as? ChecklistTextView)
        else { return }
        guard settings.extensionsEnabled else {
            toast("Command extensions are off — turn them on in Settings › Privacy")
            return
        }
        loadExtensionsIfNeeded()
        let ns = textView.string as NSString
        let caret = min(textView.selectedRange().location, ns.length)
        let lineRange = ns.lineRange(for: NSRange(location: caret, length: 0))
        let rawLine = ns.substring(with: lineRange)
        let newline = rawLine.hasSuffix("\n") ? "\n" : ""
        let line = newline.isEmpty ? rawLine : String(rawLine.dropLast())
        let contentRange = NSRange(location: lineRange.location, length: (line as NSString).length)

        switch extensionHost.run(line: line, fullText: textView.string, lineRange: nil) {
        case .notACommand:
            return
        case .unknownCommand(let name):
            toast("No extension command named ::\(name)")
        case .failure(let message):
            toast("::command failed: \(message)")
        case .replaceLine(let text):
            textView.replace(range: contentRange, with: text, selecting: nil)
        case .insertAfterLine(let text):
            let at = NSRange(location: NSMaxRange(contentRange), length: 0)
            textView.replace(range: at, with: "\n" + text, selecting: nil)
        case .replaceAll(let text):
            textView.replace(range: NSRange(location: 0, length: ns.length), with: text, selecting: nil)
        }
    }

    @objc private func openExtensionsFolder(_ note: Notification) {
        let dir = Self.extensionsDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(dir)
        extensionsLoaded = false
    }

    // MARK: - Feedback

    /// Reuses the reminder toast: one transient line at the top of the note.
    private func toast(_ message: String) {
        notesManager.reminderConfirmation = message
    }
}
