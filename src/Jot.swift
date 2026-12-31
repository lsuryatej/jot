import AppKit
import SwiftUI
import Combine
import UserNotifications

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation, UNUserNotificationCenterDelegate {
    let settings = SettingsManager.shared

    /// One model shared by every container. The panel and the popover are
    /// separate hosting views, so a per-view @StateObject would give each its
    /// own note list and let the two drift apart.
    let notesManager = NotesManager(trashRetention: SettingsManager.shared.trashRetention)

    private let hotKey = HotKeyController()
    private let appleNotes = AppleNotesSync()
    /// Sync is coalesced: AppleScript round trips take tens of milliseconds
    /// each, so following every debounced save would be far too chatty.
    private var pendingSync: DispatchWorkItem?

    var panel: FloatingPanel!
    private var statusItem: NSStatusItem?
    private var settingsWindowController: SettingsWindowController?
    /// One strip per open stretch of the chosen edge, across every display.
    /// See `EdgeTriggerGeometry.strips`.
    private var edgeTriggers: [EdgeTriggerWindow] = []
    /// The display the edge sidebar was last revealed on, by its stable
    /// number: `NSScreen` objects are replaced when the configuration
    /// changes, the number is not.
    private var edgeDisplayID: CGDirectDisplayID?
    /// The screens changed while the sidebar was sliding in; it lands
    /// against the old geometry and is re-docked on arrival.
    private var edgeNeedsRedock = false
    private var edgeAutoHideTimer: Timer?
    /// Which edge slide is in charge; stale completions check it and stand
    /// down. See `EdgeRevealState`.
    private var edgeReveal = EdgeRevealState()
    private let edgeAnimator = EdgeSlideAnimator()
    /// Guards against re-applying a mode that is already in effect. The
    /// @Published sink fires once on subscribe, which would otherwise tear the
    /// interface down and rebuild it immediately after launch.
    private var appliedMode: DisplayMode?
    var integrations: AppIntegrations?
    private(set) lazy var paletteRecents = PaletteRecents(defaults: settings.defaults)
    /// Follows which app the user is in, so it has to exist before Jot first
    /// comes to the front.
    private let frontApp = FrontAppTracker()
    private(set) lazy var tiedNotes = TiedNotes(
        front: { [frontApp] in frontApp.current },
        notes: { [notesManager] in notesManager.notes },
        apply: { [notesManager] in notesManager.applyContexts($0) }
    )
    private(set) lazy var noteMenus = NoteMenus(
        notesManager: notesManager, tiedNotes: tiedNotes,
        target: { [weak self] in
            guard let self else { return nil }
            return self.settings.displayMode.isEdgeDocked ? self.focusedCardNoteID : self.notesManager.currentNoteID
        },
        open: { [weak self] in self?.goToNote(id: $0) }
    )
    /// When Jot last left the screen, or was launched. Only means anything
    /// while it is hidden.
    private(set) var hiddenSince = Date()
    private var cancellables: Set<AnyCancellable> = []
    /// Settings, or another window of Jot's, if it was used since Jot last
    /// came to the front.
    private weak var otherWindowInUse: NSWindow?
    private var staysInJot = false

    // MARK: - Lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        CurrencyRates.bootstrap(fetchesLive: settings.fetchesLiveCurrencyRates)
        ReduceMotion.startObserving()
        UpdateChecker.check(enabled: settings.checksForUpdates)
        notesManager.timerKeyword = settings.effectiveTimerKeyword
        notesManager.pomodoroKeyword = settings.effectivePomodoroKeyword
        notesManager.reminderKeyword = settings.effectiveReminderKeyword
        notesManager.codeKeyword = settings.effectiveCodeKeyword
        notesManager.onPersist = { [weak self] _ in
            self?.scheduleAppleNotesSync()
        }
        // `willPresent` below fires for a reminder notification regardless
        // of whether this app is frontmost, as long as it's running at all
        // — which is the whole payoff: the same confetti-plus-sound moment
        // the countdown timer gets, not just a banner easy to miss in the
        // corner of the screen.
        UNUserNotificationCenter.current().delegate = self

        NSApp.mainMenu = MainMenu.build(
            target: self,
            preferencesAction: #selector(showPreferences),
            checkForUpdatesAction: #selector(updateFromMenu),
            newNoteAction: #selector(newNoteFromMenu),
            deleteNoteAction: #selector(deleteNoteFromMenu(_:)),
            globalSearchAction: #selector(requestGlobalSearch),
            commandPaletteAction: #selector(requestCommandPalette(_:)),
            moveNoteUpAction: #selector(moveNoteUp(_:)),
            moveNoteDownAction: #selector(moveNoteDown(_:)),
            nextNoteAction: #selector(nextNote(_:)),
            previousNoteAction: #selector(previousNote(_:)),
            toggleChromeAction: #selector(toggleChromeFromMenu),
            toggleChecklistAction: #selector(toggleChecklistFromMenu),
            toggleHighlightAction: #selector(toggleHighlightFromMenu),
            textSizeAction: #selector(textSizeFromMenu(_:)),
            showHelpAction: #selector(showHelp)
        )
        if let mainMenu = NSApp.mainMenu {
            MainMenu.registerSystemMenus(of: mainMenu, with: NSApp)
        }

        panel = FloatingPanel(rootView: contentView())
        panel.delegate = self
        panel.onHide = { [weak self] in
            self?.hiddenSince = Date()
            self?.noteWhetherToStay()
        }
        panel.onClose = { [weak self] in self?.returnFocus() }
        NotificationCenter.default.addObserver(
            self, selector: #selector(windowTookKeyboard), name: NSWindow.didBecomeKeyNotification, object: nil
        )
        panel.undoRouter = UndoRouter(notes: notesManager.noteUndoManager)
        EditorContextMenu.isAvailable = { [weak self] command, noteID in
            self?.editorCommandAvailable(command, noteID: noteID) ?? false
        }
        if let saved = settings.windowedFrame {
            panel.setFrame(saved, display: false)
        }
        installStatusItem()

        hotKey.onFire = { [weak self] in self?.hotKeyPressed() }
        hotKey.register(settings.hotKey)

        observeSettings()
        applyDisplayMode(settings.displayMode)

        let integrations = AppIntegrations(
            notesManager: notesManager,
            settings: settings,
            showInterface: { [weak self] in self?.showInterface() },
            toggleVisibility: { [weak self] in self?.hotKeyPressed() },
            openTodaysNote: { [weak self] in self?.openTodaysNote(nil) },
            noteMenuItems: { [weak self] in self?.noteMenus.items() ?? [] }
        )
        EditorContextMenu.extraItems = { [weak self] noteID in self?.noteMenus.items(for: noteID) ?? [] }
        integrations.install()
        self.integrations = integrations

        // A beat after launch, so it lands over the note rather than racing
        // the panel's own first appearance.
        // Decided now, shown a beat later: quitting within that beat must
        // still record that this version has been seen.
        let whatsNew = WhatsNewWindowController.consume(defaults: settings.defaults)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            whatsNew.map(WhatsNewWindowController.show)
        }
        notesManager.watchNotesFolder()
        for url in pendingURLs { integrations.handle(url) }
        pendingURLs = []

        // Deferred: setting the activation policy reorders windows
        // asynchronously, so showing in the same turn leaves the window behind
        // everything or not on screen at all.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            // Reveal-on-demand modes open when you ask for them, not on launch.
            let mode = self.settings.displayMode
            guard !mode.anchorsToStatusItem, !mode.isEdgeDocked else { return }
            self.showInterface()
        }
    }

    /// Hide Jot, and Minimize, take the window away without ordering it out.
    func applicationDidHide(_ notification: Notification) { hiddenSince = Date() }
    func windowDidMiniaturize(_ notification: Notification) { hiddenSince = Date() }

    func windowDidResize(_ notification: Notification) {
        rememberWindowedFrame()
    }

    func windowDidMove(_ notification: Notification) {
        rememberWindowedFrame()
    }

    private func rememberWindowedFrame() {
        // Only windowed modes have a size worth keeping; the docked frame is
        // derived from the screen, and a full-screen frame is the screen's,
        // not one the user chose (it would come back as a screen-sized window
        // after the next relaunch).
        guard !settings.displayMode.isEdgeDocked, panel?.isVisible == true,
              panel?.styleMask.contains(.fullScreen) == false
        else { return }
        settings.windowedFrame = panel.frame
    }

    /// `jot://` links. A link that launches the app arrives before
    /// `applicationDidFinishLaunching`, so it waits until everything exists.
    private var pendingURLs: [URL] = []

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let integrations else { pendingURLs += urls; return }
        urls.forEach(integrations.handle)
    }

    func applicationWillTerminate(_ notification: Notification) {
        integrations?.applicationWillTerminate()
        hotKey.unregister()
        // Flushed here rather than through a notification a SwiftUI view has to
        // be alive to receive: the delegate owns the model, so this cannot be
        // missed because a window happened to be closed.
        notesManager.flushForTermination()
    }

    /// In Dock mode, clicking the Dock icon should bring the note back.
    func applicationDidBecomeActive(_ notification: Notification) {
        // A copy left running across midnight should not be stuck on
        // yesterday's exchange rates until the next relaunch.
        CurrencyRates.refreshIfNeeded(fetchesLive: settings.fetchesLiveCurrencyRates)
        UpdateChecker.check(enabled: settings.checksForUpdates)
        // The watcher covers changes as they happen; this covers a disk that
        // came back, or a sync client that worked while Jot was behind it.
        notesManager.checkForExternalChanges()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showInterface()
        return true
    }

    private func contentView() -> ContentView {
        ContentView(notesManager: notesManager, settings: settings)
    }

    // MARK: - Apple Notes

    /// Waits for a pause, so that one sync covers a burst of saves.
    private func scheduleAppleNotesSync(after delay: TimeInterval = 5) {
        guard settings.syncsToAppleNotes else { return }
        pendingSync?.cancel()
        let work = DispatchWorkItem {
            Task { self.mention(await self.syncAppleNotes()) }
        }
        pendingSync = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Two-way sync has nothing to tell it that a note changed in Notes, so it
    /// looks when that is likely: Jot opening, and the user leaving Notes. Not
    /// if Notes is closed, or opening Jot would open Notes too.
    private func checkAppleNotesForChanges() {
        guard settings.syncsBothWays,
              !NSRunningApplication.runningApplications(withBundleIdentifier: Self.notesBundleID).isEmpty
        else { return }
        scheduleAppleNotesSync(after: 1)
    }

    private static let notesBundleID = "com.apple.Notes"

    private func syncAppleNotes() async -> AppleNotesSync.Result {
        let result = await appleNotes.sync(
            mode: settings.syncsBothWays ? .twoWay : .pushOnly,
            notes: { await self.notesToSync() },
            apply: { await self.applySyncEdits($0) }
        )
        if let problem = result.problem { NSLog("Jot: Apple Notes sync stopped: %@", problem) }
        return result
    }

    private func notesToSync() -> [Note] { notesManager.savedNotes }
    private func applySyncEdits(_ edits: [JotNotesEdit]) -> Set<UUID> { notesManager.applySyncEdits(edits) }

    /// What a sync nobody asked for has to say: only what the user would
    /// otherwise not know. Each note is mentioned once; see `Notice`.
    private func mention(_ result: AppleNotesSync.Result) {
        if let notice = result.notices.first {
            notesManager.reminderConfirmation = result.notices.count == 1
                ? "“\(notice.title.prefix(40))” isn’t syncing. \(notice.reason.explanation)"
                : "\(result.notices.count) notes aren’t syncing to Apple Notes"
        } else if result.conflicts > 0 {
            notesManager.reminderConfirmation = "Changed here and in Apple Notes. Both versions were kept."
        }
    }

    @objc func syncToAppleNotesNow(_ sender: Any?) {
        Task {
            let result = await syncAppleNotes()
            var lines = ["\(result.created) created and \(result.updated) updated in Apple Notes."]
            if settings.syncsBothWays { lines.append("\(result.added) added and \(result.pulled) updated in Jot.") }
            if result.conflicts > 0 { lines.append("\(result.conflicts) changed in both places. Both versions were kept.") }
            lines += result.notices.prefix(8).map { "“\($0.title.prefix(40))” isn’t syncing. \($0.reason.explanation)" }
            if result.notices.count > 8 { lines.append("\(result.notices.count - 8) more aren’t syncing.") }
            if let problem = result.problem {
                lines.append("\(problem) Check that Jot is allowed to control Notes in System Settings › Privacy & Security › Automation.")
            } else if result.failed > 0 {
                lines.append("\(result.failed) failed.")
            }
            let alert = NSAlert()
            alert.messageText = result.failed == 0 ? "Synced to Apple Notes" : "Synced with problems"
            alert.informativeText = lines.joined(separator: "\n\n")
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
    }

    // MARK: - Settings

    private func observeSettings() {
        settings.$displayMode
            .receive(on: RunLoop.main)
            .sink { [weak self] mode in self?.applyDisplayMode(mode) }
            .store(in: &cancellables)

        settings.$hotKey
            .receive(on: RunLoop.main)
            .sink { [weak self] combo in self?.hotKey.register(combo) }
            .store(in: &cancellables)

        // Release the shortcut while the recorder listens, or the currently
        // registered combo can never be pressed to re-record it.
        NotificationCenter.default.publisher(for: .jotBeginHotKeyRecording)
            .sink { [weak self] _ in self?.hotKey.unregister() }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .jotEndHotKeyRecording)
            .sink { [weak self] _ in
                guard let self else { return }
                self.hotKey.register(self.settings.hotKey)
            }
            .store(in: &cancellables)

        settings.$screenEdge
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self, self.settings.displayMode.isEdgeDocked else { return }
                self.installEdgeTrigger()
            }
            .store(in: &cancellables)

        // Displays added or removed, a resolution change, the Dock or menu
        // bar moving or resizing: every one moves the edges the strips and
        // the docked sidebar are measured from.
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self, self.settings.displayMode.isEdgeDocked else { return }
                self.installEdgeTrigger()
                self.redockAfterScreenChange()
            }
            .store(in: &cancellables)

        settings.$fetchesLiveCurrencyRates
            .receive(on: RunLoop.main)
            .sink { fetchesLive in
                // Turning it on should fetch right away, not wait for
                // tomorrow's scheduled check.
                CurrencyRates.refreshIfNeeded(fetchesLive: fetchesLive)
            }
            .store(in: &cancellables)

        settings.$timerKeyword
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.notesManager.timerKeywordDidChange(to: self.settings.effectiveTimerKeyword)
            }
            .store(in: &cancellables)

        settings.$pomodoroKeyword
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.notesManager.pomodoroKeywordDidChange(to: self.settings.effectivePomodoroKeyword)
            }
            .store(in: &cancellables)

        settings.$reminderKeyword
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.notesManager.reminderKeywordDidChange(to: self.settings.effectiveReminderKeyword)
            }
            .store(in: &cancellables)

        settings.$codeKeyword
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.notesManager.codeKeywordDidChange(to: self.settings.effectiveCodeKeyword)
            }
            .store(in: &cancellables)

        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didDeactivateApplicationNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                if app?.bundleIdentifier == Self.notesBundleID { self?.checkAppleNotesForChanges() }
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .jotRequestPinnedNote)
            .sink { [weak self] note in (note.object as? Int).map { self?.openPinnedNote($0) } }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .jotRequestCommandPalette)
            .sink { [weak self] _ in self?.requestCommandPalette(nil) }
            .store(in: &cancellables)

        // Notes carry no dates, so this is the palette's only record of which
        // were recent.
        notesManager.$currentIndex
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self, let id = self.notesManager.currentNoteID else { return }
                self.paletteRecents.noteShown(id)
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .jotRequestNewNote)
            .sink { [weak self] _ in self?.newNoteFromMenu() }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .jotRequestPrivacySettings)
            .sink { [weak self] _ in self?.openPreferences(pane: .privacy) }
            .store(in: &cancellables)

        // The object is a note id when a Screen Edge card's context menu
        // asked; the keyboard's request has none and means the current note.
        NotificationCenter.default.publisher(for: .jotRequestMoveNoteUp)
            .sink { [weak self] note in self?.moveNoteIfVisible(id: note.object as? UUID, by: -1) }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .jotRequestMoveNoteDown)
            .sink { [weak self] note in self?.moveNoteIfVisible(id: note.object as? UUID, by: +1) }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .jotRequestDeleteNote)
            .sink { [weak self] note in self?.deleteNote(id: note.object as? UUID) }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .jotLineToolMessage)
            .sink { [weak self] note in self?.notesManager.reminderConfirmation = note.object as? String }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .jotRequestTextSize)
            .sink { [weak self] note in
                guard let raw = note.object as? String, let command = TextSizeCommand(rawValue: raw) else { return }
                self?.applyTextSize(command)
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .jotRequestNextNote)
            .sink { [weak self] _ in self?.switchNoteIfVisible(by: +1) }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .jotRequestPreviousNote)
            .sink { [weak self] _ in self?.switchNoteIfVisible(by: -1) }
            .store(in: &cancellables)

        // Theme notes: the appearance is derived from the note stack itself,
        // so every edit re-derives it. Debounced because each keystroke in a
        // theme note republishes the notes array; applying at typing speed
        // re-resolves fonts and colours mid-word for no visible benefit.
        // Debounce first, then derive: deriving on every keystroke and
        // debouncing the result still did the derivation at typing speed.
        //
        // Only theme notes' text goes through, compared before the debounce:
        // typing in an ordinary note used to restart the timer on every
        // keystroke and hold a saved theme back until the typing paused.
        // `isActive` reads first lines only, so this stays cheap.
        notesManager.$notes
            .map { notes in notes.lazy.map(\.text).filter(ThemeNote.isActive) }
            .map(Array.init)
            .removeDuplicates()
            .debounce(for: .milliseconds(250), scheduler: RunLoop.main)
            .map { texts in texts.reversed().lazy.compactMap(ThemeNote.parse).first }
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] theme in self?.settings.themeOverride = theme }
            .store(in: &cancellables)

        // The panel is the only window that shows a note (Screen Edge cards,
        // the dropdown, and the global search overlay all live inside it),
        // so pinning its appearance to the paper covers every surface.
        // Computed from the published values rather than read back from
        // settings: @Published emits before the stored property changes.
        settings.$appearance
            .combineLatest(settings.$themeOverride)
            .map { SettingsManager.windowAppearanceName(for: $0, theme: $1) }
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] name in self?.panel.adoptPaperAppearance(name) }
            .store(in: &cancellables)
    }

    // MARK: - Reordering

    @objc func moveNoteUp(_ sender: Any?) {
        moveCurrentNoteIfVisible(by: -1)
    }

    @objc func moveNoteDown(_ sender: Any?) {
        moveCurrentNoteIfVisible(by: +1)
    }

    /// A move aimed at a note nobody can see would read as the shortcut doing
    /// nothing at best, and as cards shuffling in the dark at worst.
    private func moveCurrentNoteIfVisible(by delta: Int) {
        moveNoteIfVisible(id: nil, by: delta)
    }

    private func moveNoteIfVisible(id: UUID?, by delta: Int) {
        guard isInterfaceVisible, let index = noteIndex(for: id) else { return }
        notesManager.moveNote(at: index, by: delta)
    }

    /// A named note's position, or the current note's when none is named.
    private func noteIndex(for id: UUID?) -> Int? {
        guard let id else {
            return notesManager.notes.indices.contains(notesManager.currentIndex) ? notesManager.currentIndex : nil
        }
        return notesManager.notes.firstIndex { $0.id == id }
    }

    /// What the editor's context menu shows; it hides what can't act.
    private func editorCommandAvailable(_ command: EditorCommand, noteID: UUID?) -> Bool {
        switch command {
        case .bigger: return textSizeCanApply(.bigger)
        case .smaller: return textSizeCanApply(.smaller)
        case .deleteNote: return deletionIndex(for: noteID) != nil
        case .moveUp, .moveDown:
            guard isInterfaceVisible, let index = noteIndex(for: noteID) else { return false }
            return command == .moveUp ? index > 0 : index < notesManager.notes.count - 1
        }
    }

    // MARK: - Deleting

    /// File › Delete Note.
    @objc func deleteNoteFromMenu(_ sender: Any?) {
        deleteNote(id: nil)
    }

    /// Which note a Delete Note means: the one named (a Screen Edge card's
    /// own shortcut or context menu), else the focused card in Screen Edge
    /// mode, else the current note. Nil when there is nothing it can safely
    /// mean, such as the sidebar with no card focused: guessing there would
    /// delete a note the user isn't looking at.
    private func deletionIndex(for id: UUID?) -> Int? {
        guard isInterfaceVisible else { return nil }
        let target = id ?? (settings.displayMode.isEdgeDocked ? focusedCardNoteID : nil)
        let index: Int?
        if let target {
            index = notesManager.notes.firstIndex { $0.id == target }
        } else {
            index = settings.displayMode.isEdgeDocked ? nil : notesManager.currentIndex
        }
        guard let index, notesManager.canDeleteNote(at: index) else { return nil }
        return index
    }

    var focusedCardNoteID: UUID? {
        (panel?.firstResponder as? ChecklistTextView)?.noteID
    }

    /// Undoable through Edit › Undo Delete Note; see `NotesManager.deleteNote`.
    private func deleteNote(id: UUID?) {
        guard let index = deletionIndex(for: id) else { return }
        guard notesManager.deleteNote(at: index) else {
            guard notesManager.canDeleteNote(at: index) else { return }
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = "The note wasn't deleted"
            alert.informativeText = "Jot couldn't save a copy to Recently Deleted, so the note is still here. Check that there is free space on your Mac, then try again."
            alert.runModal()
            return
        }
    }

    // MARK: - Text size

    /// Format › Font › Bigger, Smaller, Actual Size.
    @objc func textSizeFromMenu(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let command = TextSizeCommand(rawValue: raw)
        else { return }
        applyTextSize(command)
    }

    /// The single-note editor shows the current note's own size when it has
    /// one, so that is what changes there, the same value the header's size
    /// slider sets. Screen Edge cards all draw at the global size, so there
    /// it is the global size that changes. A theme note that sets a size
    /// overrides both, so nothing applies while one does.
    private func textSizeCanApply(_ command: TextSizeCommand) -> Bool {
        guard isInterfaceVisible, settings.themeOverride?.fontSize == nil else { return false }
        if settings.displayMode.isEdgeDocked {
            let global = settings.noteFontSize
            return command.canApply(
                to: global == SettingsManager.defaultFontSize ? nil : global,
                inherited: SettingsManager.defaultFontSize
            )
        }
        return command.canApply(to: notesManager.currentFontSize, inherited: settings.noteFontSize)
    }

    private func applyTextSize(_ command: TextSizeCommand) {
        guard textSizeCanApply(command) else { return }
        if settings.displayMode.isEdgeDocked {
            settings.noteFontSize = command.resized(settings.noteFontSize, inherited: SettingsManager.defaultFontSize)
                ?? SettingsManager.defaultFontSize
        } else {
            notesManager.currentFontSize = command.resized(
                notesManager.currentFontSize,
                inherited: settings.noteFontSize
            )
        }
    }

    // MARK: - Switching

    @objc func nextNote(_ sender: Any?) {
        switchNoteIfVisible(by: +1)
    }

    @objc func previousNote(_ sender: Any?) {
        switchNoteIfVisible(by: -1)
    }

    /// Same visibility guard as `moveCurrentNoteIfVisible`, and the same
    /// bounds `NotesManager.nextNote`/`previousNote` already enforce — this
    /// just picks which one to call.
    private func switchNoteIfVisible(by delta: Int) {
        guard isInterfaceVisible else { return }
        delta > 0 ? notesManager.nextNote() : notesManager.previousNote()
    }

    /// The View menu's item posts the same notification Cmd+/ does in the
    /// text view; ContentView owns `showsHeader`/`showsFooter` and is the
    /// only thing observing it.
    @objc private func toggleChromeFromMenu() {
        NotificationCenter.default.post(name: .jotRequestToggleChrome, object: nil)
    }

    /// The Format menu's items post the same notifications the header's
    /// Checklist/Highlight buttons do; the text view observes and applies
    /// them to itself directly.
    @objc private func toggleChecklistFromMenu() {
        NotificationCenter.default.post(name: .jotRequestToggleChecklistFromHeader, object: nil)
    }

    @objc private func toggleHighlightFromMenu() {
        NotificationCenter.default.post(name: .jotRequestToggleHighlightFromHeader, object: nil)
    }

    /// Greys out the move items at the ends of the list, or whenever the panel
    /// is hidden, instead of letting them click into nothing, and retitles the
    /// items whose wording follows state. Every other item targeted here is
    /// always enabled.
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(toggleChromeFromMenu):
            menuItem.title = MainMenu.chromeToggleTitle(
                showsHeader: settings.showsHeader,
                showsFooter: settings.showsFooter
            )
            // The edge stack has no header or footer to show or hide.
            return !settings.displayMode.isEdgeDocked
        case #selector(updateFromMenu):
            let state = currentUpdateItemState
            menuItem.title = state.title
            return state.isEnabled
        case #selector(deleteNoteFromMenu(_:)):
            return deletionIndex(for: nil) != nil
        case #selector(textSizeFromMenu(_:)):
            guard let raw = menuItem.representedObject as? String,
                  let command = TextSizeCommand(rawValue: raw)
            else { return false }
            return textSizeCanApply(command)
        case #selector(moveNoteUp(_:)):
            return isInterfaceVisible && notesManager.currentIndex > 0
        case #selector(moveNoteDown(_:)):
            return isInterfaceVisible && notesManager.currentIndex < notesManager.notes.count - 1
        // The same answers the header chevrons, swipes and side buttons use.
        // Next stays enabled at the last note because it starts a new one
        // there, exactly as a swipe always has; only a blank last note is the
        // end of the line.
        case #selector(previousNote(_:)):
            return isInterfaceVisible && notesManager.canGoToPreviousNote
        case #selector(nextNote(_:)):
            return isInterfaceVisible && notesManager.canGoToNextNote
        default:
            return true
        }
    }

    // MARK: - Display modes

    private func applyDisplayMode(_ mode: DisplayMode) {
        guard appliedMode != mode else { return }

        let wasVisible = isInterfaceVisible
        // At once: the panel is about to be restyled and moved, so a slide
        // out would be animating a window that no longer looks like it.
        hideInterface(animated: false)
        appliedMode = mode

        let desiredPolicy: NSApplication.ActivationPolicy =
            mode.wantsRegularActivationPolicy ? .regular : .accessory
        let policyChanged = NSApp.activationPolicy() != desiredPolicy
        if policyChanged {
            NSApp.setActivationPolicy(desiredPolicy)
        }

        panel.apply(mode: mode)

        if mode.isEdgeDocked {
            installEdgeTrigger()
        } else {
            edgeTriggers.forEach { $0.orderOut(nil) }
            edgeTriggers = []
            restoreWindowedFrame()
        }

        guard wasVisible else { return }

        if policyChanged {
            // AppKit reorders windows on the next turn after a policy change;
            // showing synchronously here loses the window.
            DispatchQueue.main.async { [weak self] in self?.showInterface() }
        } else {
            showInterface()
        }
    }

    // MARK: - Visibility

    /// A sidebar sliding away is already hidden as far as every command is
    /// concerned: the hide was asked for, so the next toggle means show and
    /// reverses the slide rather than being swallowed by it.
    var isInterfaceVisible: Bool {
        guard let panel, panel.isVisible else { return false }
        return edgeReveal.phase != .concealing
    }

    /// The edge sidebar is out, or on its way out of the edge towards the
    /// user. False mid-hide, so a click or hot key then reverses the hide.
    private var isEdgeRevealedOrArriving: Bool {
        panel.isVisible && edgeReveal.isArrivingOrShown
    }

    /// On screen is not the same as in front of you.
    ///
    /// The panel spends most of its life visible without the keyboard:
    /// Floating mode is a non-activating panel that deliberately never steals
    /// focus, Menu Bar mode is an ordinary window that ends up behind whatever
    /// the user clicked next, and every mode loses the keyboard the moment the
    /// user goes back to the app they were working in. Keying a toggle off
    /// `isInterfaceVisible` alone therefore took the hide branch on a note the
    /// user could not type in and, in Floating mode, could barely see over the
    /// window it was behind — which read as the press doing nothing, and made
    /// the second press look like the one that worked. Issue #8.
    ///
    /// Deliberately not `NSApp.isActive` as well. In Floating and Screen Edge
    /// modes the panel carries `.nonactivatingPanel`, which is exactly the
    /// style mask that lets it hold the keyboard while the app is not
    /// frontmost, so demanding app activation here would break the deliberate
    /// dismiss in the two modes that need it most.
    private var isInterfaceFocused: Bool {
        guard isInterfaceVisible else { return false }
        return Self.hasKeyboard(isKey: panel.isKeyWindow, isActive: NSApp.isActive, isInFront: isInFront)
    }

    /// What macOS says, which can differ from `NSApp.isActive`. Coming back to
    /// Jot from another app while a folder chooser was open once left Jot in
    /// front, and typed into, without AppKit ever being told. No window counts
    /// as key then, and activating again does nothing since Jot already is in
    /// front, so every press of the hot key showed a note that was showing.
    private var isInFront: Bool { NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid() }

    static func hasKeyboard(isKey: Bool, isActive: Bool, isInFront: Bool) -> Bool {
        isKey || (isInFront && !isActive)
    }

    enum ToggleAction {
        case show
        case hide
    }

    /// Split out as a pure function so the rule itself is checkable without a
    /// window server; `tests/ui/PanelToggleTests.swift` covers both this table
    /// and the real panel state it is fed.
    static func toggleAction(isVisible: Bool, isFocused: Bool) -> ToggleAction {
        isVisible && isFocused ? .hide : .show
    }

    /// The hot key and a left click on the menu bar icon both land here.
    func toggleVisibility() {
        switch Self.toggleAction(isVisible: isInterfaceVisible, isFocused: isInterfaceFocused) {
        case .hide: hideInterface()
        case .show: showInterface()
        }
    }

    /// Back to the app the user came from, now that the note is going away.
    ///
    /// macOS does not do this by itself: with its only window gone Jot stays
    /// the active app, and what is typed next goes nowhere. Not while the user
    /// is in another of Jot's windows, or already somewhere else.
    private func returnFocus() {
        guard NSApp.isActive || isInFront, !staysInJot, NSApp.modalWindow == nil,
              let app = frontApp.toReturnTo else { return }
        NSApp.yieldActivation(to: app)
        app.activate(from: .current)
    }

    /// Asked before the note goes: as it does, macOS hands the keyboard to
    /// whichever other window Jot has open, used or not.
    private func noteWhetherToStay() { staysInJot = otherWindowInUse?.isVisible == true }

    @objc private func windowTookKeyboard(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window !== panel, window.styleMask.contains(.titled)
        else { return }
        otherWindowInUse = window
    }

    func applicationDidResignActive(_ notification: Notification) { otherWindowInUse = nil }

    func showInterface() {
        checkAppleNotesForChanges()
        if settings.displayMode.isEdgeDocked {
            // Already out, focus elsewhere: hand it the keyboard rather than
            // sliding it in from off screen a second time. Same distinction
            // the edge strip's own click handler makes in `installEdgeTrigger`.
            if isEdgeRevealedOrArriving {
                focusPanel()
                return
            }
            // Reached here from the hot key or the menu bar, both deliberate.
            revealFromEdge(activating: true)
            return
        }
        if settings.displayMode.anchorsToStatusItem {
            anchorPanelToStatusItem()
        }
        // An edge fade leaves alpha wherever it stopped; windowed modes
        // never animate it, so they always show fully opaque.
        panel.alphaValue = 1
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        panel.focusEditor()
    }

    // MARK: - Screen edge

    /// Puts a strip on every open stretch of the chosen edge, reusing the
    /// windows already there. Called again whenever the edge or the screens
    /// change.
    private func installEdgeTrigger() {
        let edge = settings.screenEdge
        var strips = EdgeTriggerGeometry.strips(
            screens: NSScreen.screens.map { (frame: $0.frame, visible: $0.visibleFrame) },
            edge: edge
        )
        if strips.isEmpty, let screen = NSScreen.main {
            // Cannot happen with real displays (one of them is outermost),
            // but never leave the sidebar with no way in.
            strips = EdgeTriggerGeometry.strips(
                screens: [(frame: screen.frame, visible: screen.visibleFrame)], edge: edge
            )
        }
        while edgeTriggers.count < strips.count {
            edgeTriggers.append(EdgeTriggerWindow { [weak self] activating in
                guard let self else { return }
                if self.isEdgeRevealedOrArriving {
                    // Already out: a click on the bar should still hand it focus.
                    if activating { self.focusPanel() }
                    return
                }
                self.revealFromEdge(activating: activating)
            })
        }
        while edgeTriggers.count > strips.count {
            edgeTriggers.removeLast().orderOut(nil)
        }
        for (window, strip) in zip(edgeTriggers, strips) {
            window.position(at: strip, edge: edge)
            // orderFrontRegardless: the strip has to appear without activating
            // the app, or pushing the cursor at the edge would steal focus
            // from whatever the user is actually working in.
            window.orderFrontRegardless()
        }
    }

    /// The display under the pointer: where the user is, for a reveal from
    /// the strip, the hot key or the menu bar alike.
    private func screenUnderPointer() -> NSScreen? {
        let screens = NSScreen.screens
        let index = EdgeTriggerGeometry.screenIndex(
            containing: NSEvent.mouseLocation, frames: screens.map(\.frame)
        )
        return index.map { screens[$0] } ?? NSScreen.main
    }

    /// The display the sidebar was revealed on, if it is still connected.
    private var edgeScreen: NSScreen? {
        guard let edgeDisplayID else { return nil }
        return NSScreen.screens.first { $0.displayID == edgeDisplayID }
    }

    /// After the screens change, a sidebar that is out moves to the new
    /// docked frame on its display (or, if that display is gone, the one
    /// under the pointer) at once. One mid-slide is re-docked when it lands;
    /// one sliding away is gone, and the next reveal measures afresh.
    private func redockAfterScreenChange() {
        guard panel.isVisible else { return }
        switch edgeReveal.phase {
        case .shown:
            redock()
        case .revealing:
            edgeNeedsRedock = true
        case .hidden, .concealing:
            break
        }
    }

    private func redock() {
        edgeNeedsRedock = false
        let screen = edgeScreen ?? screenUnderPointer()
        edgeDisplayID = screen?.displayID
        guard let frames = edgeFrames(on: screen), panel.frame != frames.docked else { return }
        panel.setFrame(frames.docked, display: true)
    }

    /// Docks the note full-height against the chosen edge and slides it in.
    ///
    /// `activating` is false when the hot side triggered this. Revealing on
    /// hover must never take the keyboard: the pointer reaching a screen edge
    /// is usually incidental, and stealing focus there sends the user's next
    /// keystrokes into this note instead of the app they were working in.
    ///
    /// Called mid-hide, it reverses from wherever the panel has got to, in
    /// the time the remaining distance needs, rather than jumping back off
    /// screen and starting over.
    private func revealFromEdge(activating: Bool) {
        // Only a hide still under way is reversed from where it is; anything
        // else (first reveal, after a mode switch) starts from the edge.
        let interrupting = panel.isVisible && edgeReveal.phase == .concealing
        // A fresh reveal comes out on the display the user is on; reversing
        // a hide stays on the display that hide is leaving.
        let screen = interrupting ? (edgeScreen ?? screenUnderPointer()) : screenUnderPointer()
        guard let frames = edgeFrames(on: screen) else { return }
        edgeDisplayID = screen?.displayID
        edgeNeedsRedock = false
        let token = edgeReveal.beginReveal()

        // Under Reduce Motion the sidebar never travels: it is placed docked
        // and only its alpha animates, 0 to 1, over the same duration.
        let style = MotionPolicy.edgeReveal(reduceMotion: ReduceMotion.isEnabled)
        let start = EdgeRevealGeometry.revealStart(
            style: style, interrupting: interrupting,
            currentFrame: panel.frame, currentAlpha: panel.alphaValue, frames: frames
        )
        let target = EdgeRevealGeometry.revealTarget(frames: frames)
        panel.alphaValue = start.alpha
        panel.setFrame(start.frame, display: false)

        if !interrupting {
            // Lay the content out and draw it at its final size while the
            // panel is still off screen (or transparent). Ordered front with
            // a stale backing store, the first frames showed SwiftUI settling
            // into a new size mid-slide.
            panel.contentView?.layoutSubtreeIfNeeded()
            panel.display()
        }

        switch EdgeRevealGeometry.keyTiming(activating: activating) {
        case .beforeFirstFrame:
            // Keyed now, off screen, so the caret and key-state redraw are
            // done before the slide is visible instead of on landing.
            focusPanel()
        case .never:
            panel.orderFrontRegardless()
        }

        let duration: TimeInterval
        switch style {
        case .slide:
            duration = EdgeRevealGeometry.slideDuration(
                fromX: start.frame.minX, toX: target.frame.minX, frames: frames
            )
        case .fade:
            duration = EdgeRevealGeometry.fadeDuration(fromAlpha: start.alpha, toAlpha: target.alpha)
        }

        edgeAnimator.run(
            panel, from: start, to: target, duration: duration, direction: .reveal
        ) { [weak self] in
            guard let self else { return }
            // A hide (or a newer reveal) took over mid-slide: nothing to
            // land, and nothing to focus on a panel leaving the screen.
            guard self.edgeReveal.finish(token) else { return }
            // Keyed before the slide began; only if something took the
            // keyboard away during it does landing hand it back.
            if activating, !self.panel.isKeyWindow { self.focusPanel() }
            if self.edgeNeedsRedock { self.redock() }
            self.startEdgeAutoHide()
        }
    }

    /// The reveal played backwards: the same straight path back past the
    /// edge (or, under Reduce Motion, the same fade to transparent) over the
    /// same duration, on the reveal's curve reversed in time. A reveal
    /// arriving before it lands reverses it; see `revealFromEdge`.
    private func concealToEdge() {
        // Already sliding away: let that slide finish rather than cutting it.
        guard edgeReveal.phase != .concealing else { return }
        hiddenSince = Date()
        guard let frames = edgeFrames(on: edgeScreen ?? panel.screen ?? NSScreen.main),
              let token = edgeReveal.beginConceal() else {
            hideImmediately()
            return
        }

        let style = MotionPolicy.edgeReveal(reduceMotion: ReduceMotion.isEnabled)
        let target = EdgeRevealGeometry.concealTarget(style: style, frames: frames)
        let duration: TimeInterval
        switch style {
        case .slide:
            duration = EdgeRevealGeometry.slideDuration(
                fromX: panel.frame.minX, toX: target.frame.minX, frames: frames
            )
        case .fade:
            duration = EdgeRevealGeometry.fadeDuration(fromAlpha: panel.alphaValue, toAlpha: target.alpha)
        }

        let from = EdgeRevealGeometry.Pose(frame: panel.frame, alpha: panel.alphaValue)
        edgeAnimator.run(
            panel, from: from, to: target, duration: duration, direction: .conceal
        ) { [weak self] in
            guard let self else { return }
            // A show arrived mid-slide and reversed it: leave it out.
            guard self.edgeReveal.finish(token) else { return }
            self.panel.orderOut(nil)
            self.panel.alphaValue = 1
        }
    }

    /// The docked and just-off-screen frames on `screen` for the current
    /// edge and width.
    private func edgeFrames(on screen: NSScreen?) -> (docked: CGRect, hidden: CGRect)? {
        guard let visible = (screen ?? NSScreen.main)?.visibleFrame else { return nil }
        return EdgeRevealGeometry.frames(
            visible: visible, width: CGFloat(settings.edgeWidth), edge: settings.screenEdge
        )
    }

    /// Puts the note back to the size it had before it was docked.
    ///
    /// Docking rewrites the frame to the full height of the screen. Without
    /// this, switching away from edge mode — or just pressing the shortcut
    /// afterwards — left a full-height window.
    private func restoreWindowedFrame() {
        let target = settings.windowedFrame ?? NSRect(x: 0, y: 0, width: 400, height: 420)
        guard panel.frame.size != target.size || panel.frame.origin != target.origin else { return }
        panel.setFrame(target, display: false)
        if settings.windowedFrame == nil {
            panel.center()
        }
    }

    private func focusPanel() {
        panel.makeKeyAndOrderFront(nil)
        panel.focusEditor()
    }

    /// Hides the edge note once the pointer leaves it.
    ///
    /// Polled rather than driven by tracking areas: the content is an
    /// NSHostingView, and threading a tracking area through SwiftUI to get one
    /// mouseExited is more machinery than five checks a second.
    private func startEdgeAutoHide() {
        edgeAutoHideTimer?.invalidate()
        // Timer's closure type is not statically known to run on the main
        // actor even though `scheduledTimer` always fires on the run loop
        // that scheduled it — main, here. `assumeIsolated` states that fact
        // to the compiler rather than hopping queues for no reason.
        edgeAutoHideTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.settings.displayMode.isEdgeDocked else { return }
                guard self.panel.isVisible else {
                    self.stopEdgeAutoHide()
                    return
                }
                // While it holds the keyboard the user is typing in it, so leave it.
                guard !self.panel.isKeyWindow else { return }

                let pointer = NSEvent.mouseLocation
                let generous = self.panel.frame.insetBy(dx: -12, dy: -12)
                guard !generous.contains(pointer) else { return }

                self.stopEdgeAutoHide()
                self.hideInterface()
            }
        }
    }

    private func stopEdgeAutoHide() {
        edgeAutoHideTimer?.invalidate()
        edgeAutoHideTimer = nil
    }

    /// Positions the note directly under the menu bar icon, clamped so it never
    /// hangs off the edge of the screen it is anchored to.
    private func anchorPanelToStatusItem() {
        guard let buttonWindow = statusItem?.button?.window else { return }

        // Status items are laid out asynchronously. Before that lands the frame
        // is empty, which would pin the note to the bottom-left corner.
        guard buttonWindow.frame.height > 0 else { return }

        // The status item's own window frame is already in screen coordinates.
        // Converting through the button gave a rect from the wrong space, which
        // put the note in the middle of the screen instead of under the icon.
        let buttonRect = buttonWindow.frame
        let screen = NSScreen.screens.first { $0.frame.intersects(buttonRect) } ?? NSScreen.main
        let size = panel.frame.size

        var x = buttonRect.midX - size.width / 2
        if let visible = screen?.visibleFrame {
            x = min(max(x, visible.minX + 8), visible.maxX - size.width - 8)
        }
        panel.setFrameOrigin(NSPoint(x: x, y: buttonRect.minY - size.height - 6))
    }

    /// Edge mode slides the sidebar back out the way it came; every other
    /// mode, and any caller passing `animated: false`, orders out at once.
    private func hideInterface(animated: Bool = true) {
        stopEdgeAutoHide()
        tiedNotes.cancelLookup()
        guard let panel else { return }
        noteWhetherToStay()
        if animated, settings.displayMode.isEdgeDocked, panel.isVisible {
            concealToEdge()
        } else {
            hideImmediately()
        }
        // Not while switching display modes, which hides and shows again.
        if animated { returnFocus() }
    }

    private func hideImmediately() {
        edgeAnimator.cancel()
        edgeReveal.reset()
        panel?.orderOut(nil)
        panel?.alphaValue = 1
    }

    // MARK: - Status item

    /// A menu bar icon, so the app is reachable when the hot key is unavailable.
    ///
    /// This is LSUIElement with no Dock icon outside Dock mode; without this, a
    /// hot key claimed by another app left the running process unreachable
    /// short of `pkill`.
    private func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(
            systemSymbolName: "note.text",
            accessibilityDescription: "Jot"
        )
        item.button?.target = self
        item.button?.action = #selector(statusItemClicked)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        statusItem = item
    }

    @objc private func statusItemClicked() {
        guard let event = NSApp.currentEvent else {
            toggleVisibility()
            return
        }

        // Left click toggles; right click opens the menu. Assigning
        // NSStatusItem.menu outright would make left click open the menu too,
        // costing the one-click toggle that is the point of the icon.
        if event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            showStatusMenu()
        } else {
            toggleVisibility()
        }
    }

    private func showStatusMenu() {
        // validateMenuItem retitles the update row and disables it while an
        // update runs, so a second run can't start.
        let menu = MainMenu.buildStatusMenu(
            target: self,
            isInterfaceVisible: isInterfaceVisible,
            updateTitle: currentUpdateItemState.title,
            toggleAction: #selector(toggleFromMenu),
            newNoteAction: #selector(newNoteFromMenu),
            deleteNoteAction: #selector(deleteNoteFromMenu(_:)),
            updateAction: #selector(updateFromMenu),
            preferencesAction: #selector(showPreferences),
            quitAction: #selector(quit)
        )
        if let extra = integrations?.statusMenuItems(),
           let delete = menu.items.firstIndex(where: { $0.action == #selector(deleteNoteFromMenu(_:)) }) {
            for (offset, item) in ([NSMenuItem.separator()] + extra).enumerated() {
                menu.insertItem(item, at: delete + 1 + offset)
            }
        }

        statusItem?.menu = menu
        statusItem?.button?.performClick(nil)
        // Detach immediately so the next left click toggles instead of
        // reopening this menu.
        statusItem?.menu = nil
    }

    /// Not `toggleVisibility`: this item is a labelled command rather than a
    /// blind toggle, and its title was decided from `isInterfaceVisible` when
    /// the menu was built. An item reading "Hide Jot" that brought the note
    /// forward instead would be worse than the two-press bug it comes from.
    @objc private func toggleFromMenu() {
        isInterfaceVisible ? hideInterface() : showInterface()
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    private var currentUpdateItemState: MainMenu.UpdateItemState {
        MainMenu.updateItemState(
            isUpdating: UpdateChecker.shared.isUpdating,
            availableVersion: UpdateChecker.shared.availableVersion
        )
    }

    /// The update row in both the app menu and the status item's menu.
    @objc private func updateFromMenu() {
        switch currentUpdateItemState.action {
        case .install: UpdateChecker.shared.performUpdate()
        case .check: checkForUpdatesNow()
        }
    }

    /// A check someone asked for always answers: up to date, or what is
    /// available with the choice to install it now. Before, a check that
    /// found something said nothing, and the news only surfaced the next
    /// time the status item's menu happened to be opened.
    private func checkForUpdatesNow() {
        Task {
            await UpdateChecker.shared.forceCheck()
            // An accessory app's alert would otherwise open behind whatever
            // app is frontmost.
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            if UpdateChecker.shared.availableVersion != nil, UpdateChecker.brewForCaskInstall() == nil {
                // Not a Homebrew install: performUpdate's own alert already
                // says what is available and offers the download.
                UpdateChecker.shared.performUpdate()
            } else if let available = UpdateChecker.shared.availableVersion {
                alert.messageText = "Jot \(available) is available"
                alert.informativeText = "Install it now? Jot relaunches when the update finishes."
                alert.addButton(withTitle: "Install Update")
                alert.addButton(withTitle: "Later")
                if alert.runModal() == .alertFirstButtonReturn {
                    UpdateChecker.shared.performUpdate()
                }
            } else {
                let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
                alert.messageText = "You're up to date"
                alert.informativeText = "Jot \(version) is the latest version."
                alert.runModal()
            }
        }
    }

    /// Help › Jot Help. The README is the manual.
    @objc private func showHelp() {
        NSWorkspace.shared.open(UpdateChecker.helpPage)
    }

    // MARK: - Preferences

    /// Cmd+N. Unconditional, like the edge sidebar's own + button: always
    /// appends a fresh note and switches to it, regardless of whether the
    /// current note is blank.
    @objc private func newNoteFromMenu() {
        notesManager.appendNote()
        if isInterfaceVisible {
            if !settings.displayMode.isEdgeDocked { panel.focusEditor() }
        } else {
            showInterface()
        }
    }

    /// Cmd+Shift+F, from the menu. The text view handles the same shortcut
    /// directly too (see PlainTextEditor.performKeyEquivalent), since the
    /// menu isn't reliably consulted for key equivalents outside Dock mode.
    /// Both paths post the same notification; ContentView owns the overlay.
    @objc private func requestGlobalSearch() {
        if !isInterfaceVisible {
            showInterface()
        }
        NotificationCenter.default.post(name: .jotRequestGlobalSearch, object: nil)
    }

    /// ⌘, and the status menu's Settings item. Opens on the pane last
    /// viewed (HIG: restore the most recently viewed pane), or just brings
    /// the window forward if it is already open.
    @objc func showPreferences() {
        openPreferences(pane: nil)
    }

    /// `pane` switches to that pane first; nil keeps whichever pane the
    /// window last showed. The window is built once and kept, so its panes
    /// keep their state between opens.
    func openPreferences(pane: SettingsCategory?) {
        if settingsWindowController == nil {
            settingsWindowController = SettingsWindowController(
                settings: settings, notesManager: notesManager, initialPane: pane
            )
        }
        settingsWindowController?.show(pane: pane)
    }

    // MARK: - Reminder notifications

    /// Fires whenever a notification is about to display, whether or not
    /// this app is the frontmost one — background/accessory apps still get
    /// this callback as long as they're running, which is what makes it
    /// usable here at all. Only a `remind` directive's own notifications
    /// (identified by `reminderIdentifierPrefix`) trigger the in-app
    /// celebration; anything else notifying through this app in the future
    /// would otherwise silently inherit fireworks it never asked for.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        let identifier = notification.request.identifier
        Task { @MainActor in
            if identifier.hasPrefix(reminderIdentifierPrefix) {
                CelebrationWindowController.fire(
                    style: self.settings.celebrationStyle,
                    sound: self.settings.timerSound
                )
            }
        }
        completionHandler([.banner, .sound])
    }
}

final class FloatingPanel: NSPanel {
    init(rootView: ContentView) {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 420),
            styleMask: [.titled, .resizable, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )

        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        // Re-decided per mode in `apply(mode:)`: never while edge-docked.
        isMovableByWindowBackground = true
        backgroundColor = .clear // handled in SwiftUI
        hasShadow = true
        isOpaque = false
        center()

        contentView = NSHostingView(rootView: rootView)
    }

    /// Which Window and View menu commands apply. Set by `apply(mode:)`.
    private var mode: DisplayMode = .floating

    /// Edit › Undo and Redo span the editor's typing and the notes list
    /// (deleting a note). Set once by AppDelegate.
    var undoRouter: UndoRouter? {
        didSet {
            undoRouter?.observeText(undoManager)
            undoRouter?.onNotesAction = { [weak self] in
                // Typing after a delete is a new step, not more of the run
                // the delete interrupted.
                (self?.firstResponder as? NSTextView)?.breakUndoCoalescing()
            }
        }
    }

    /// NSWindow's own `undo:`/`redo:` (which Edit › Undo reaches through the
    /// responder chain) only know this window's undo manager; these defer to
    /// the router so a note deletion can be undone too.
    @objc func undo(_ sender: Any?) {
        currentUndoManager(for: .undo)?.undo()
    }

    @objc func redo(_ sender: Any?) {
        currentUndoManager(for: .redo)?.redo()
    }

    private func currentUndoManager(for direction: UndoRouter.Direction) -> UndoManager? {
        guard let undoRouter else {
            let own = undoManager
            return (direction == .undo ? own?.canUndo : own?.canRedo) == true ? own : nil
        }
        return undoRouter.manager(for: direction, text: undoManager)
    }

    /// Window level, Spaces behaviour, and focus-stealing all differ per mode.
    func apply(mode: DisplayMode) {
        self.mode = mode
        hidesOnDeactivate = mode.hidesOnDeactivate
        animationBehavior = mode.windowAnimationBehavior

        // A panel docked flush against the screen edge has nothing to close,
        // minimise, or zoom, and the traffic lights read as a stray window.
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            standardWindowButton(button)?.isHidden = mode.isEdgeDocked
        }
        // Borderless while docked: the sidebar is a surface, not a window.
        if mode.isEdgeDocked {
            titlebarAppearsTransparent = true
        }
        // Nor can it be dragged: background-dragging the docked sidebar left
        // it stranded off its edge until the next reveal snapped it back.
        isMovable = mode.allowsWindowDrag
        isMovableByWindowBackground = mode.allowsWindowDrag
        // Dock mode is a normal app window, so its yellow button and
        // Window › Minimize work; elsewhere there is no Dock icon to return to.
        if mode.allowsMinimize {
            styleMask.insert(.miniaturizable)
        } else {
            styleMask.remove(.miniaturizable)
        }
        // Every note is already on screen as a card; there is no "current
        // note" for Back/Forward to move between.
        handlesNavigationButtons = !mode.isEdgeDocked

        if mode.wantsFloatingLevel {
            level = .floating
            isFloatingPanel = true
            collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            // Dropdown mode needs to take focus so you can type into it, and to
            // dismiss itself the moment focus moves elsewhere. Floating mode
            // stays out of the way of whatever you are typing in.
            if mode.isEdgeDocked || !mode.hidesOnDeactivate {
                styleMask.insert(.nonactivatingPanel)
            } else {
                styleMask.remove(.nonactivatingPanel)
            }
        } else {
            level = .normal
            isFloatingPanel = false
            collectionBehavior = [.fullScreenPrimary]
            // Dock and Menu Bar modes are ordinary windows; a non-activating
            // panel there would refuse to take focus when clicked.
            styleMask.remove(.nonactivatingPanel)
        }
    }

    /// A scratchpad you have to click before typing in is a scratchpad that
    /// costs you the thought you opened it to capture.
    func focusEditor() {
        guard let contentView, let textView = Self.firstTextView(in: contentView) else { return }
        makeFirstResponder(textView)
    }

    static func firstTextView(in view: NSView) -> NSTextView? {
        if let textView = view as? NSTextView { return textView }
        for subview in view.subviews {
            if let found = firstTextView(in: subview) { return found }
        }
        return nil
    }

    /// False while docked to a screen edge; see `apply(mode:)`.
    private(set) var handlesNavigationButtons = true

    /// A mouse's Back/Forward buttons anywhere on the panel the editor does not
    /// cover: the header, the footer, the margins. Over the text,
    /// `SwipeScrollView` answers first, through the swipe path. Here, with no
    /// swipe to borrow, the press posts exactly what Cmd-Option-Left/Right
    /// post, so all three inputs land on `NotesManager`'s one rule for the ends.
    override func otherMouseDown(with event: NSEvent) {
        guard handlesNavigationButtons,
              let direction = MouseNavigationButton.direction(forButtonNumber: event.buttonNumber)
        else {
            super.otherMouseDown(with: event)
            return
        }
        NotificationCenter.default.post(
            name: direction == .left ? .jotRequestNextNote : .jotRequestPreviousNote,
            object: nil
        )
    }

    /// Called as the window leaves the screen, however it is told to.
    var onHide: (() -> Void)?

    override func orderOut(_ sender: Any?) {
        if isVisible { onHide?() }
        super.orderOut(sender)
    }

    // Closing must only hide. Outside Dock mode there is no Dock icon, so a real
    // close would leave the app running and reachable only by hot key.
    override func close() {
        orderOut(nil)
        onClose?()
    }

    /// Called after Escape, Cmd+W or the red button has hidden the window.
    var onClose: (() -> Void)?

    /// Cmd+. must not take the note away.
    ///
    /// Nothing here binds that chord. It is AppKit's second binding for
    /// `cancelOperation:`, and NSPanel answers that selector by closing
    /// itself, so a chord that means Cancel in half the apps on the machine
    /// silently dismissed the window. Recoverable from the hot key or the menu
    /// bar icon, but surprising and documented nowhere. Issue #11.
    ///
    /// Escape arrives at that same selector and, measured rather than assumed,
    /// dismisses the panel today wherever nothing claims it earlier (the
    /// global search overlay takes it through `.onExitCommand`, and the hot-key
    /// recorder in PreferencesView takes it to abandon a recording). By the
    /// time `cancelOperation:` is called the two are indistinguishable by
    /// selector, so the chord is caught one step earlier instead, here, where
    /// the event itself is in hand. Escape carries no Command modifier and is
    /// never offered as a key equivalent at all, so it is untouched by this.
    ///
    /// Nothing else in the app wants Cmd+. — `PlainTextEditor` claims a list of
    /// chords and this is not one of them — so returning true simply swallows
    /// it rather than shadowing an existing binding.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if Self.isCommandPeriod(event) { return true }
        return super.performKeyEquivalent(with: event)
    }

    /// The backstop for the same chord, for any route to `cancelOperation:`
    /// that does not pass a key equivalent through the window first. Kept
    /// deliberately: the override above is what the tests can observe, since
    /// `NSApp.currentEvent` is only the keystroke when AppKit's own run loop
    /// dequeued it, but in the running app this is the layer that matches
    /// Apple's own description of where the chord ends up.
    override func cancelOperation(_ sender: Any?) {
        guard !Self.isCommandPeriod(NSApp.currentEvent) else { return }
        super.cancelOperation(sender)
    }

    /// The chord as an event. `charactersIgnoringModifiers` rather than the
    /// key code, so a layout that puts the period somewhere else is still
    /// matched by the character the user actually typed.
    static func isCommandPeriod(_ event: NSEvent?) -> Bool {
        guard let event, event.type == .keyDown || event.type == .keyUp else { return false }
        guard event.modifierFlags.contains(.command) else { return false }
        return event.charactersIgnoringModifiers == "."
    }

    /// The Window menu's Minimize and Zoom and the View menu's Enter Full
    /// Screen reach this window whenever it is key. AppKit's own validation
    /// only looks at the style mask, which says nothing about a sidebar
    /// docked to an edge or a dropdown pinned under the menu bar icon.
    override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(undo(_:)):
            let manager = currentUndoManager(for: .undo)
            menuItem.title = manager?.undoMenuItemTitle ?? "Undo"
            return manager != nil
        case #selector(redo(_:)):
            let manager = currentUndoManager(for: .redo)
            menuItem.title = manager?.redoMenuItemTitle ?? "Redo"
            return manager != nil
        case #selector(performMiniaturize(_:)):
            return mode.allowsMinimize && super.validateMenuItem(menuItem)
        case #selector(performZoom(_:)):
            return mode.allowsZoom && super.validateMenuItem(menuItem)
        case #selector(toggleFullScreen(_:)):
            // super first: it is what retitles Enter/Exit Full Screen.
            let allowed = super.validateMenuItem(menuItem)
            return mode.allowsFullScreen && allowed
        default:
            return super.validateMenuItem(menuItem)
        }
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

private extension NSScreen {
    /// The display's stable number, which survives configuration changes
    /// that replace the `NSScreen` object itself.
    var displayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}
