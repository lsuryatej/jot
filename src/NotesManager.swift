import Foundation
import Combine

/// A timer directive found in note text, e.g. "5m timer".
struct TimerDirective: Equatable {
    /// The exact matched text. Used to tell "the user typed a new directive"
    /// apart from "the user edited some unrelated part of a note that happens
    /// to still contain the old directive".
    let source: String
    let duration: TimeInterval
}

/// A Pomodoro directive found in note text, e.g. "pomodoro 25/5" — work
/// minutes, then break minutes, separated by a slash.
struct PomodoroDirective: Equatable {
    let source: String
    let workDuration: TimeInterval
    let breakDuration: TimeInterval
}

/// Which half of a Pomodoro cycle is currently counting down.
enum PomodoroPhase: Equatable {
    case work
    case rest
}

final class NotesManager: ObservableObject {
    @Published var notes: [Note] = [Note()]

    /// Convenience for call sites that only care about the text.
    var texts: [String] { notes.map(\.text) }

    /// Where each note's caret and scroll were left this session. Not
    /// published and not saved: nothing redraws because of it, and it means
    /// nothing after a relaunch.
    let viewStates = NoteViewStateStore()

    /// The note on screen, or nil while there is none.
    var currentNoteID: UUID? {
        notes.indices.contains(currentIndex) ? notes[currentIndex].id : nil
    }

    /// Seeds the newly-current note's directive tracking on every change,
    /// covering every way this can be reassigned — swipe/keyboard
    /// navigation, `addNewNote`, `deleteNote`, `moveNote`, and a direct jump
    /// from global search (`ContentView.jumpTo`) alike — without each of
    /// those call sites needing to remember to do it themselves. See
    /// `seedIfNeeded` for why this matters.
    @Published var currentIndex: Int = 0 {
        didSet {
            guard notes.indices.contains(currentIndex) else { return }
            let id = notes[currentIndex].id
            if id != shownNoteID {
                // Going to another note is what ends the writing of this one.
                if lastEditedID == shownNoteID { lastEditedID = nil }
                shownNoteID = id
            }
            seedIfNeeded(noteID: id, text: notes[currentIndex].text)
        }
    }

    /// Set when something about storage needs saying: a folder that is not
    /// there, a note changed in two places. Shown until the user closes it (set
    /// it to nil), or until it stops being true.
    @Published var storageProblem: StorageProblem?

    /// A running countdown now survives navigating away from the note that
    /// started it — it used to be cleared on every note switch, which read
    /// as the timer just vanishing with nothing to say it was still running
    /// elsewhere. `ContentView`'s overlay already renders outside the
    /// per-note content, so it keeps showing across a switch for free once
    /// this stops being cleared.
    @Published private(set) var activeTimerEnd: Date?
    /// Set only while `activeTimerEnd` belongs to a Pomodoro cycle rather than
    /// a plain timer, so the overlay can label the countdown "Work"/"Break"
    /// instead of the bare clock a plain timer gets.
    @Published private(set) var activePomodoroPhase: PomodoroPhase?
    /// Which note the running countdown belongs to — nil when nothing is
    /// running. Lets the overlay name it when it's not the note on screen,
    /// and lets `evaluateTimer` tell "editing the note that actually owns
    /// this" apart from "editing some other, unrelated note" now that a
    /// countdown outlives navigating away from its note.
    @Published private(set) var activeTimerOwnerID: UUID?

    /// The most recently *seen* directive text in each note, keyed by note
    /// id — one shared `timerSource` string used to be enough when a timer
    /// only ever belonged to whichever note was current. Per-note now:
    /// switching to a different note that happens to already contain old
    /// directive text must not spontaneously start (or restart) anything
    /// just because that note got edited somewhere unrelated later.
    private var seenTimerSource: [UUID: String] = [:]
    /// Same role as `seenTimerSource`, for Pomodoro directives.
    private var seenPomodoroSource: [UUID: String] = [:]
    /// The timer and Pomodoro directives each note had when last looked at,
    /// so one that was only moved is not taken for a new one.
    private var knownCountdowns: [UUID: Countdowns] = [:]
    /// Reminders have no shared slot to fight over — any number can be
    /// pending at once, across any number of notes — so this tracks a *set*
    /// of directive-source strings per note rather than one. A source
    /// present here is believed to already have a pending system
    /// notification, whether scheduled this session or seeded from a note
    /// that already contained the text when first displayed (see
    /// `seedIfNeeded`); a source that drops out of this set on the next
    /// evaluation had its directive edited or deleted, and its notification
    /// is cancelled to match.
    private var seenReminderSources: [UUID: Set<ReminderDirective.Key>] = [:]
    /// When each reminder this session scheduled is due, per note and
    /// source. Only so that undoing a note's deletion can put back exactly
    /// the notifications deleting it cancelled: re-parsing "remind in 10
    /// minutes" at undo time would move it, and "remind 3pm" after 3pm
    /// would roll it to tomorrow.
    private var scheduledReminderDates: [UUID: [ReminderDirective.Key: Date]] = [:]
    /// A brief confirmation message ("Reminder set for Today at 3:00 PM"),
    /// set the moment a genuinely new `remind` directive is scheduled.
    /// `ContentView` shows this as a transient toast and is responsible for
    /// clearing it back to nil once shown — this only ever sets a fresh
    /// value, matching the write-only shape `swipeFeedback` already uses in
    /// `ContentView` for the same kind of "say what just happened" chip.
    @Published var reminderConfirmation: String?

    /// Non-nil while Collect Clipboard is running: how many items it has
    /// added so far, for the footer. Owned by AppDelegate's collector.
    @Published var clipboardCollectionCount: Int?

    /// Appends text to the note with this id, wherever it sits in the list.
    /// Collect Clipboard and `jot://append` add to a specific note, not
    /// whichever one happens to be on screen by the time the text arrives.
    @discardableResult
    func append(_ item: String, toNoteWithID id: UUID) -> Bool {
        guard let index = notes.firstIndex(where: { $0.id == id }) else { return false }
        setText(ClipboardCollector.appending(item, to: notes[index].text), at: index)
        return true
    }
    /// Notes whose directive text has already been recorded once this
    /// session, so `seedIfNeeded` only ever does that once per note rather
    /// than re-deriving it (harmlessly, but needlessly) on every visit.
    private var seededNoteIDs: Set<UUID> = []

    /// The durations a running cycle alternates between. Set when a cycle
    /// starts, read every time a phase fires to know how long the next one
    /// runs — `activeTimerEnd` alone can't say that once it's been reset for
    /// the next phase.
    private var pomodoroCycle: PomodoroDirective?

    /// Configurable via Preferences; "5m <keyword>" starts a countdown.
    var timerKeyword: String = "timer"

    /// Configurable via Preferences; "<keyword> 25/5" starts a Pomodoro cycle.
    var pomodoroKeyword: String = "pomodoro"

    /// Configurable via Preferences; "<keyword> 3pm" schedules a wall-clock
    /// reminder.
    var reminderKeyword: String = "remind"

    /// Configurable via Preferences; a note whose first line is this keyword
    /// is code, and none of the directives above apply inside it.
    var codeKeyword: String = CodeBlock.defaultKeyword

    /// Note-level undo: deleting a note and putting it back. Separate from
    /// the editor's typing stack, which is cleared whenever the note on
    /// screen changes (see `ChecklistTextView.loadNoteText`) and so could
    /// never hold an action that itself changes the note on screen.
    /// `UndoRouter` interleaves the two behind one Edit › Undo. Grouping is
    /// explicit rather than by event, so it behaves the same in the headless
    /// tests as in the running app.
    let noteUndoManager: UndoManager = {
        let manager = UndoManager()
        manager.groupsByEvent = false
        return manager
    }()

    /// The one that last undid or redid something, in any editor. Undoing
    /// puts back a timer's line, and that is not typing it.
    private weak var lastUndoManager: UndoManager?
    private var undoObservers: Set<AnyCancellable> = []
    private var isUndoing: Bool { lastUndoManager.map { $0.isUndoing || $0.isRedoing } ?? false }

    private let store: NoteStore
    /// Notes whose files are to go with the next save that reaches the folder:
    /// deleted ones, once Recently Deleted has them, and ones left blank.
    private var pendingDeletions: Set<UUID> = []
    /// The note last typed in. Not always `currentIndex`: Screen Edge shows
    /// every note as a card of its own.
    private var lastEditedID: UUID?
    private var shownNoteID: UUID?
    private var lastProblem: StorageProblem?
    private var watcher: FolderWatcher?
    private var pendingCheck: DispatchWorkItem?
    /// The text daily notes were made with, for the ones made this session.
    /// See `isUntouched`.
    private var newDailyTexts: [UUID: String] = [:]
    private var lastEdited: Date?
    private var lastRang: Date?
    private let trashStore: TrashStore

    /// Recently Deleted, newest first. A deleted note with any text lands
    /// here instead of vanishing; before this, the only way back was digging
    /// through the dated copies in `Backups/` by hand.
    @Published private(set) var trashedNotes: [TrashedNote] = []

    /// How long Recently Deleted keeps a note. Set from Settings; purging
    /// happens at launch, after every delete, and whenever this changes.
    var trashRetention: TrashRetention = .default {
        didSet { purgeTrash() }
    }

    private var pendingSave: DispatchWorkItem?
    private let saveDebounce: TimeInterval
    private let reminderScheduler: ReminderScheduling

    init(
        store: NoteStore = NoteStore(),
        trashStore: TrashStore? = nil,
        saveDebounce: TimeInterval = 0.6,
        reminderScheduler: ReminderScheduling = SystemReminderScheduler(),
        trashRetention: TrashRetention = .default
    ) {
        self.store = store
        // Before the purge below: purging with the default 30 days first
        // would delete what a saved "Never" or "90 days" was keeping.
        self.trashRetention = trashRetention
        self.trashStore = trashStore ?? TrashStore(fileURL: store.trashFileURL)
        self.saveDebounce = saveDebounce
        self.reminderScheduler = reminderScheduler
        self.notes = NoteClaims.oneOfEach(store.load())
        self.trashedNotes = self.trashStore.load()
        self.currentIndex = max(0, notes.count - 1)
        // `currentIndex`'s didSet is not guaranteed to fire for this same
        // assignment (property observers on a `@Published` value set during
        // this class's own `init` are not reliable — see the font-size
        // clamp bug in `SettingsManager.init` for the same lesson learned
        // the hard way), so the initial note is seeded explicitly here too.
        // `seedIfNeeded` is idempotent, so this never double-seeds.
        shownNoteID = currentNoteID
        if notes.indices.contains(currentIndex) {
            seedIfNeeded(noteID: notes[currentIndex].id, text: notes[currentIndex].text)
        }
        purgeTrash()
        noteStorageProblem()
        for name in [Notification.Name.NSUndoManagerWillUndoChange, .NSUndoManagerWillRedoChange] {
            NotificationCenter.default.publisher(for: name)
                .sink { [weak self] in self?.lastUndoManager = $0.object as? UndoManager }
                .store(in: &undoObservers)
        }
    }

    // MARK: - Text

    var currentText: String {
        get { notes.indices.contains(currentIndex) ? notes[currentIndex].text : "" }
        set {
            guard notes.indices.contains(currentIndex) else { return }
            let id = notes[currentIndex].id
            notes[currentIndex].text = newValue
            lastEditedID = id
            lastEdited = Date()
            evaluateTimer(in: newValue, noteID: id)
            evaluateReminders(in: newValue, noteID: id)
            scheduleSave()
        }
    }

    // MARK: - Per-note typography

    /// Nil means this note has never had its own font set, so display falls
    /// back to `SettingsManager.noteFontName`.
    var currentFontName: String? {
        get { notes.indices.contains(currentIndex) ? notes[currentIndex].fontName : nil }
        set {
            guard notes.indices.contains(currentIndex) else { return }
            notes[currentIndex].fontName = newValue
            scheduleSave()
        }
    }

    var currentFontSize: Double? {
        get { notes.indices.contains(currentIndex) ? notes[currentIndex].fontSize : nil }
        set {
            guard notes.indices.contains(currentIndex) else { return }
            notes[currentIndex].fontSize = newValue
            scheduleSave()
        }
    }

    // MARK: - Indexed access (edge stack)

    func text(at index: Int) -> String {
        notes.indices.contains(index) ? notes[index].text : ""
    }

    func setText(_ newValue: String, at index: Int) {
        guard notes.indices.contains(index) else { return }
        let id = notes[index].id
        // A card that was never current has never been seeded, so the
        // directives already in its text must be recorded as seen before the
        // edit is evaluated, or any keystroke would restart them.
        seedIfNeeded(noteID: id, text: notes[index].text)
        notes[index].text = newValue
        lastEditedID = id
        lastEdited = Date()
        // Unconditional now, not just for whichever card happens to be
        // `currentIndex`: Screen Edge mode shows every note as its own
        // editable card, and a timer/Pomodoro directive typed into any of
        // them should start counting down, not just the one that happened
        // to be current when the mode was entered.
        evaluateTimer(in: newValue, noteID: id)
        evaluateReminders(in: newValue, noteID: id)
        scheduleSave()
    }

    /// Nil means "size to content" — a Screen Edge card's default, and what
    /// every card was before a resize handle existed at all.
    func cardHeight(at index: Int) -> Double? {
        notes.indices.contains(index) ? notes[index].cardHeight : nil
    }

    /// Setting nil is how the resize handle's double-click resets a card
    /// back to sizing itself to its content.
    func setCardHeight(_ newValue: Double?, at index: Int) {
        guard notes.indices.contains(index) else { return }
        notes[index].cardHeight = newValue
        scheduleSave()
    }

    /// Unconditional, unlike addNewNote: the stack shows every note at once, so
    /// there is no ambiguity about which blank one you meant.
    func appendNote() {
        notes.append(Note())
        currentIndex = notes.count - 1
        flush()
    }

    /// What Delete Note can act on: any note while there are several, and
    /// the only one as long as it has something in it to clear.
    func canDeleteNote(at index: Int) -> Bool {
        guard notes.indices.contains(index) else { return false }
        return notes.count > 1 || !notes[index].isBlank
    }

    /// Everything undoing a deletion needs to put the note back as it was.
    private struct DeletedNote {
        let note: Note
        let index: Int
        /// The only note is cleared rather than removed, so undo refills it.
        let wasCleared: Bool
        /// Reminders the deletion cancelled that had not fired yet.
        let pendingReminders: [ReminderDirective.Key: Date]
    }

    /// Deletes a note, undoably ("Delete Note"). The note on screen stays the
    /// one the user was reading; if that is the note deleted, the next one
    /// takes its place, or the previous one when it was last. The only note
    /// is never removed, just emptied, so the model always has a note.
    @discardableResult
    func deleteNote(at index: Int) -> Bool {
        guard canDeleteNote(at: index) else {
            flush()
            return false
        }
        let id = notes[index].id
        let now = Date()
        let deleted = DeletedNote(
            note: notes[index],
            index: index,
            wasCleared: notes.count == 1,
            pendingReminders: (scheduledReminderDates[id] ?? [:]).filter { $0.value > now }
        )
        // Recently Deleted keeps it beyond this session's undo stack, which
        // is gone on quit. If that copy can't be written, the note stays:
        // deleting it anyway would leave it only in memory.
        guard moveToTrash(notes[index], at: index) else { return false }
        pendingDeletions.insert(id)
        guard notes.count > 1 else {
            // Never leave the model with nothing to address. The blank note
            // left behind gets an id of its own: keeping the deleted one's
            // made the next thing written there share it, and deleting that
            // too replaced the first note in Recently Deleted. It gets no pin,
            // tie or date either: those left with the note and come back with it.
            notes[index] = Note(fontName: notes[index].fontName, fontSize: notes[index].fontSize,
                                cardHeight: notes[index].cardHeight)
            forgetTimerState(for: id)
            flush()
            registerUndo(restoring: deleted)
            return true
        }
        // Which note the user is actually looking at, captured by identity
        // before the array shifts under it. Clamping the index alone was
        // wrong for every deletion below the current one: with [A, B, C]
        // showing B, deleting A left `currentIndex` at 1, which is now C, so
        // the note on screen silently changed to one the user never asked
        // for. The clamp happened to give the right answer when the current
        // note was last, or was the one being deleted, which is why it
        // survived. `moveNote` just below already tracks the current note by
        // id across its mutation; this is the same approach.
        //
        // Beyond the visible note, `currentIndex`'s `didSet` seeds timer
        // tracking for whichever note it lands on, and `validateMenuItem` in
        // Jot.swift reads it to enable the move and switch items, so a wrong
        // index quietly spread further than the one thing it looked like.
        let currentID = notes.indices.contains(currentIndex) ? notes[currentIndex].id : nil
        forgetTimerState(for: id)
        notes.remove(at: index)
        if let currentID, currentID != id, let stillThere = notes.firstIndex(where: { $0.id == currentID }) {
            currentIndex = stillThere
        } else {
            // The current note itself was deleted, so there is no identity to
            // restore. Falling to whatever now sits at that index (clamped to
            // the end) is the existing behaviour and is what a user deleting
            // the note they are looking at expects.
            currentIndex = min(currentIndex, notes.count - 1)
        }
        flush()
        registerUndo(restoring: deleted)
        return true
    }

    private func registerUndo(restoring deleted: DeletedNote) {
        // During an undo or redo the manager is already inside a group of its
        // own, and nesting one here is harmless.
        noteUndoManager.beginUndoGrouping()
        noteUndoManager.registerUndo(withTarget: self) { $0.restore(deleted) }
        noteUndoManager.setActionName("Delete Note")
        noteUndoManager.endUndoGrouping()
    }

    /// The undo of `deleteNote`: the same note, id and all, back at its old
    /// position (or the end, if the list has since grown shorter), and shown,
    /// so the undo is visible rather than happening somewhere off screen.
    /// Registers the redo, which is simply deleting it again.
    private func restore(_ deleted: DeletedNote) {
        var note = deleted.note
        var list = notesMakingWay(for: note)
        let position: Int
        if let existing = list.firstIndex(where: { $0.id == note.id }), list[existing].text.isEmpty {
            // The cleared only-note, still there and still empty: refill it.
            list[existing] = note
            position = existing
        } else if deleted.wasCleared, list.count == 1, list[0].text.isEmpty {
            // The blank that replaced it, untouched since: the note takes its
            // place rather than landing beside an empty one.
            list[0] = note
            position = 0
        } else {
            if list.contains(where: { $0.id == note.id }) {
                // The cleared note has been written in since. Its new text is
                // not the undo's to overwrite, so the old content comes back
                // beside it as a note of its own.
                note = note.duplicate()
            }
            position = min(deleted.index, list.count)
            list.insert(note, at: position)
        }
        // A pin given to another note in the meantime stays there.
        notes = NoteClaims.oneOfEach(list, before: notes)
        // Lands on the restored note, and `currentIndex`'s didSet seeds its
        // directives as already seen: a countdown the delete stopped stays
        // stopped rather than starting again from the top.
        currentIndex = position
        // The reminders the delete cancelled, put back exactly as they were.
        let now = Date()
        let title = note.title == "Untitled note" ? "Reminder" : note.title
        for (key, fireDate) in deleted.pendingReminders where fireDate > now {
            reminderScheduler.schedule(
                identifier: reminderIdentifier(noteID: note.id, key: key),
                fireDate: fireDate,
                title: title,
                body: key.source
            )
            scheduledReminderDates[note.id, default: [:]][key] = fireDate
        }
        // Out of Recently Deleted too, so it isn't listed there while it's in
        // the notes again, but only once the notes file has it.
        if flush(), trashedNotes.contains(where: { $0.id == deleted.note.id }) {
            trashedNotes = TrashStore.removing(id: deleted.note.id, from: trashedNotes)
            trashStore.save(trashedNotes)
        }

        // Redo finds the note by id, not by the index it had now: a note
        // added or removed in between would put a different note there.
        let restoredID = notes[position].id
        noteUndoManager.beginUndoGrouping()
        noteUndoManager.registerUndo(withTarget: self) { manager in
            if let index = manager.notes.firstIndex(where: { $0.id == restoredID }) {
                manager.deleteNote(at: index)
            }
        }
        noteUndoManager.setActionName("Delete Note")
        noteUndoManager.endUndoGrouping()
    }

    /// A deleted note leaves nothing to point back to: an orphaned countdown
    /// running for a note that no longer exists would be actively confusing,
    /// not just untidy, so it's cancelled outright rather than left running.
    /// The blank-instead-of-removed path above (the last note left) hits
    /// this too, since blanking the text there bypasses `evaluateTimer`
    /// entirely — nothing else would ever notice the directive is gone.
    /// Any pending reminders that note owned are cancelled the same way, for
    /// the same reason — see `forgetReminderState`.
    private func forgetTimerState(for noteID: UUID) {
        if activeTimerOwnerID == noteID {
            activeTimerEnd = nil
            activePomodoroPhase = nil
            pomodoroCycle = nil
            activeTimerOwnerID = nil
        }
        seenTimerSource[noteID] = nil
        seenPomodoroSource[noteID] = nil
        knownCountdowns[noteID] = nil
        seededNoteIDs.remove(noteID)
        forgetReminderState(for: noteID)
    }

    /// Cancels every pending reminder notification belonging to `noteID`.
    /// Unlike the timer's single slot, there is no "owner" check needed here
    /// — every source this note ever had a reminder for is tracked in
    /// `seenReminderSources`, whether it was scheduled this session or
    /// merely seeded from text a previous session already scheduled.
    private func forgetReminderState(for noteID: UUID) {
        cancelReminders(seenReminderSources[noteID] ?? [], noteID: noteID)
        scheduledReminderDates[noteID] = nil
        seenReminderSources[noteID] = nil
    }

    private func cancelReminders(_ keys: Set<ReminderDirective.Key>, noteID: UUID) {
        guard !keys.isEmpty else { return }
        reminderScheduler.cancel(identifiers: keys.map { reminderIdentifier(noteID: noteID, key: $0) })
        for key in keys { scheduledReminderDates[noteID]?[key] = nil }
    }

    // MARK: - Navigation

    func previousNote() {
        guard currentIndex > 0 else { return }
        purgeEmptyNotesPreservingCurrent()
        // No timer bookkeeping here any more: `currentIndex`'s `didSet`
        // seeds the note being switched to on its own, and a running
        // countdown belonging to some other note is meant to keep going
        // regardless of where navigation lands.
        currentIndex = max(0, currentIndex - 1)
        flush()
    }

    func nextNote() {
        if currentIndex < notes.count - 1 {
            purgeEmptyNotesPreservingCurrent()
            currentIndex = min(notes.count - 1, currentIndex + 1)
            flush()
        } else {
            addNewNote()
        }
    }

    /// Whether Back has anywhere to go. Every control that moves backwards
    /// (swipe, Cmd-Option-Left, the mouse's Back button, the header chevron,
    /// View › Previous Note) enables itself from this.
    var canGoToPreviousNote: Bool {
        currentIndex > 0
    }

    /// Whether `nextNote()` would do anything. One rule for every control:
    /// forward past the last note starts a new note, so the only dead end is
    /// a last note that is still blank, where a new note is refused.
    var canGoToNextNote: Bool {
        currentIndex < notes.count - 1
            || !currentText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Jumps straight to one note, as the header's note menu does. Picked by
    /// identity rather than index because, exactly like stepping, the jump
    /// first tidies away blank notes, which can shift every index after
    /// them. The note being left and the note chosen are both kept even if
    /// blank: one is where you were, the other is where you asked to go.
    func goToNote(id: UUID) {
        guard notes.indices.contains(currentIndex),
              notes[currentIndex].id != id,
              notes.contains(where: { $0.id == id })
        else { return }

        let currentID = notes[currentIndex].id
        forgetFiles(ofBlankNotesExcept: [currentID, id])
        notes.removeAll { hasNothingToKeep($0) && $0.id != currentID && $0.id != id }
        guard let target = notes.firstIndex(where: { $0.id == id }) else { return }
        currentIndex = target
        flush()
    }

    func addNewNote() {
        // Refuse to stack blank notes on top of a blank note.
        guard !currentText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        notes.append(Note())
        currentIndex = notes.count - 1
        flush()
    }

    // MARK: - Pins

    /// Pins the note to Cmd+`number`, taking the number off the note that had
    /// it. False when there is no such note or number.
    @discardableResult
    func setPin(_ number: Int, forNoteWithID id: UUID) -> Bool {
        guard let pinned = PinnedNotes.pinning(number, to: id, in: notes) else { return false }
        guard pinned != notes else { return true }
        notes = pinned
        scheduleSave()
        return true
    }

    func unpin(noteWithID id: UUID) {
        guard let index = notes.firstIndex(where: { $0.id == id }), notes[index].pin != nil else { return }
        notes[index].pin = nil
        scheduleSave()
    }

    /// Shows the note on Cmd+`number`. False when nothing is pinned there.
    @discardableResult
    func goToPin(_ number: Int) -> Bool {
        guard let note = PinnedNotes.note(for: number, in: notes) else { return false }
        goToNote(id: note.id)
        return true
    }

    // MARK: - Ties

    /// Sets, moves and removes ties, for `TiedNotes`. A tie given to one note
    /// comes off any other, whether or not the changes say so.
    func applyContexts(_ changes: [ContextChange]) {
        var list = notes
        for change in changes {
            guard let index = list.firstIndex(where: { $0.id == change.noteID }) else { continue }
            if let context = change.context {
                for other in list.indices where list[other].context.map({ ContextRules.isSame($0, context) }) == true {
                    list[other].context = nil
                }
            }
            list[index].context = change.context
        }
        guard list != notes else { return }
        notes = list
        scheduleSave()
    }

    // MARK: - Daily note

    /// Shows the note for the day `date` falls on, making it if there is none,
    /// and returns its id. The day is worked out on every call, so asking
    /// after midnight gives a new note and leaves yesterday's alone.
    @discardableResult
    func openDailyNote(on date: Date = Date(), calendar: Calendar = .current, locale: Locale = .current) -> UUID {
        let key = DailyNote.key(for: date, calendar: calendar)
        // The command-line tool or another Mac may just have made it.
        if !notes.contains(where: { $0.daily == key }) { checkForExternalChanges() }

        let text = DailyNote.text(for: date, calendar: calendar, locale: locale)
        let id: UUID
        if let index = notes.firstIndex(where: { $0.daily == key }) {
            id = notes[index].id
            if notes[index].isBlank {
                // Emptied, heading and all. Asked for again, it starts again.
                notes[index].text = text
                newDailyTexts[id] = text
                scheduleSave()
            }
        } else {
            let note = Note(text: text, daily: key)
            id = note.id
            newDailyTexts[id] = text
            notes.append(note)
        }
        goToNote(id: id)
        return id
    }

    /// A daily note nobody has written in, pinned or tied, and that has no
    /// file. It counts as blank: it is not saved, synced or kept in Recently
    /// Deleted, and it goes when the user moves on, or looking at today's note
    /// would leave a file behind every day. One that does have a file is never
    /// treated this way, so a file is not removed for holding only a heading.
    private func isUntouched(_ note: Note) -> Bool {
        guard let text = newDailyTexts[note.id] else { return false }
        return note.text == text && note.daily != nil && note.pin == nil && note.context == nil
            && store.fileURL(of: note.id) == nil
    }

    private func hasNothingToKeep(_ note: Note) -> Bool { note.isBlank || isUntouched(note) }

    /// The notes as they are saved, and as sync should see them: an untouched
    /// daily note is the blank note it counts as.
    var savedNotes: [Note] {
        guard !newDailyTexts.isEmpty else { return notes }
        return notes.map { note in
            guard isUntouched(note) else { return note }
            var blank = note
            blank.text = ""
            return blank
        }
    }

    /// The list without an untouched note for the same day as `note`, which is
    /// coming back and has something in it.
    private func notesMakingWay(for note: Note) -> [Note] {
        guard note.daily != nil else { return notes }
        return notes.filter { $0.id == note.id || $0.daily != note.daily || !isUntouched($0) }
    }

    // MARK: - Fresh note

    /// Shows a blank note, using one that is there before making another. A
    /// blank note with a pin, tie or date is not up for grabs: what is typed
    /// next would turn up under Cmd+1.
    func openFreshNote() {
        if let current = notes.first(where: { $0.id == currentNoteID }), isFresh(current) { return }
        if let blank = notes.last(where: isFresh) {
            goToNote(id: blank.id)
        } else {
            let note = Note()
            notes.append(note)
            goToNote(id: note.id)
        }
    }

    private func isFresh(_ note: Note) -> Bool {
        note.isBlank && note.pin == nil && note.context == nil && note.daily == nil
    }

    /// For the hotkey, as Jot opens: goes to a fresh note if Jot has been
    /// hidden for as long as `delay`. True when it did.
    ///
    /// - hiddenSince: when Jot last left the screen (its launch, if it has not
    ///   been shown yet), nil if it was on screen already. Read it before
    ///   showing the window.
    /// - isEditing: whether the editor has marked text, which is not in the
    ///   note yet and so cannot be seen from here.
    @discardableResult
    func openFreshNoteIfIdle(
        after delay: FreshNote.Delay, hiddenSince: Date?, tiedNoteMatched: Bool,
        isEditing: Bool = false, now: Date = Date()
    ) -> Bool {
        let answer = FreshNote.answer(for: FreshNote.Situation(
            delay: delay,
            lastUsed: hiddenSince.map { max($0, lastEdited ?? $0) },
            now: now,
            tiedNoteMatched: tiedNoteMatched,
            isTimerRinging: isTimerRinging(at: now),
            isEditing: isEditing || clipboardCollectionCount != nil,
            isOpenNoteBlank: notes.first { $0.id == currentNoteID }.map(isFresh) ?? false
        ))
        guard answer == .freshNote else { return false }
        openFreshNote()
        return true
    }

    /// A countdown is at its end, or has only just been: opening Jot now is
    /// most likely to see to it.
    private func isTimerRinging(at now: Date) -> Bool {
        if let end = activeTimerEnd, end <= now { return true }
        return lastRang.map { abs(now.timeIntervalSince($0)) < FreshNote.ringingTime } ?? false
    }

    // MARK: - Reordering

    /// Moves one note to another position in the list.
    ///
    /// `to` follows the `Array.move(fromOffsets:toOffset:)` convention SwiftUI's
    /// `onMove` uses: the destination is counted in the array *before* the note
    /// is removed, so "drop before whatever sits at index 2" passes 2. Under
    /// that convention `to == from` and `to == from + 1` both leave every note
    /// where it started, which is what makes them the early-exit slots.
    ///
    /// The current note is tracked by identity across the move rather than by
    /// doing arithmetic on `currentIndex`, so reordering never changes which
    /// note the user is looking at — including when it is the one being moved.
    /// A timer running on a moved note keeps running, and no purging happens:
    /// moving is not navigating.
    func moveNote(from source: Int, to destination: Int) {
        guard source != destination, source != destination - 1 else { return }
        guard notes.indices.contains(source),
              notes.indices.contains(currentIndex),
              destination >= 0, destination <= notes.count
        else { return }

        let currentID = notes[currentIndex].id
        let note = notes.remove(at: source)
        notes.insert(note, at: destination > source ? destination - 1 : destination)
        // The current note cannot be absent here — moves remove nothing — so
        // the fallback only exists to keep the compiler and future edits honest.
        currentIndex = notes.firstIndex(where: { $0.id == currentID }) ?? min(currentIndex, notes.count - 1)
        scheduleSave()
    }

    /// Walks the current note through the list by keyboard: negative is toward
    /// the top, positive toward the bottom, clamped at both ends. Moving down
    /// one slot targets `currentIndex + 2` under the onMove convention —
    /// `+ 1` is the do-nothing slot — and `notes.count` itself is a legal
    /// destination meaning "to the very end".
    func moveCurrentNote(by delta: Int) {
        moveNote(at: currentIndex, by: delta)
    }

    /// The same walk for any note, such as the Screen Edge card a context
    /// menu was opened on. The current note stays current.
    func moveNote(at index: Int, by delta: Int) {
        let target = delta < 0
            ? max(0, index + delta)
            : min(notes.count, index + delta + 1)
        moveNote(from: index, to: target)
    }

    // MARK: - Timers

    /// Matches "90s timer", "5m timer", "2h timer" (case-insensitive).
    ///
    /// The keyword is configurable, so the pattern is built per keyword and
    /// cached rather than compiled as a constant.
    private static var patternCache: [String: NSRegularExpression] = [:]
    private static let patternCacheLock = NSLock()

    static func timerRegex(keyword: String) -> NSRegularExpression? {
        let keyword = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        let effective = keyword.isEmpty ? "timer" : keyword

        patternCacheLock.lock()
        defer { patternCacheLock.unlock() }

        if let cached = patternCache[effective] { return cached }
        let escaped = NSRegularExpression.escapedPattern(for: effective)
        guard let regex = try? NSRegularExpression(
            pattern: "([0-9]+)\\s*([smh])\\s*" + escaped,
            options: .caseInsensitive
        ) else { return nil }
        patternCache[effective] = regex
        return regex
    }

    static func firstTimerDirective(in text: String, keyword: String = "timer") -> TimerDirective? {
        guard let regex = timerRegex(keyword: keyword) else { return nil }
        // Fenced code is something to read, not an instruction to Jot.
        let text = CodeFence.masked(text)
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              let amount = Int(ns.substring(with: match.range(at: 1)))
        else { return nil }

        let unit = ns.substring(with: match.range(at: 2)).lowercased()
        let multiplier: TimeInterval
        switch unit {
        case "s": multiplier = 1
        case "h": multiplier = 3600
        default:  multiplier = 60
        }

        return TimerDirective(
            source: ns.substring(with: match.range(at: 0)),
            duration: TimeInterval(amount) * multiplier
        )
    }

    /// Matches "pomodoro 25/5", "pomodoro 60/10" (case-insensitive) — the
    /// keyword, then work minutes and break minutes separated by a slash.
    /// Keyword leads here rather than trailing like the plain timer's "5m
    /// timer": read as "a pomodoro of 25 on, 5 off" rather than a bare
    /// duration, which is how it was specified.
    private static var pomodoroPatternCache: [String: NSRegularExpression] = [:]
    private static let pomodoroPatternCacheLock = NSLock()

    static func pomodoroRegex(keyword: String) -> NSRegularExpression? {
        let keyword = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        let effective = keyword.isEmpty ? "pomodoro" : keyword

        pomodoroPatternCacheLock.lock()
        defer { pomodoroPatternCacheLock.unlock() }

        if let cached = pomodoroPatternCache[effective] { return cached }
        let escaped = NSRegularExpression.escapedPattern(for: effective)
        guard let regex = try? NSRegularExpression(
            pattern: escaped + "\\s+([0-9]+)\\s*/\\s*([0-9]+)",
            options: .caseInsensitive
        ) else { return nil }
        pomodoroPatternCache[effective] = regex
        return regex
    }

    static func firstPomodoroDirective(in text: String, keyword: String = "pomodoro") -> PomodoroDirective? {
        guard let regex = pomodoroRegex(keyword: keyword) else { return nil }
        // Fenced code is something to read, not an instruction to Jot.
        let text = CodeFence.masked(text)
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              let workMinutes = Int(ns.substring(with: match.range(at: 1))),
              let breakMinutes = Int(ns.substring(with: match.range(at: 2))),
              // Both halves must be a real duration. A cycle alternates
              // between them forever, so a zero-length phase fires the
              // instant it starts: "pomodoro 0/0" put the app in a tight
              // loop firing the celebration (a full-screen confetti window
              // and a sound) on every single tick, with no way out but
              // editing the directive away. "pomodoro 0/5" is the same
              // fault spread thinner, a celebration every five minutes
              // forever. A plain "0m timer" is unaffected and still fires
              // once, because a timer ends rather than repeating.
              // Rejecting the directive here rather than clamping it means
              // degenerate text stays inert, the same way any other
              // unparseable line does.
              workMinutes > 0, breakMinutes > 0
        else { return nil }

        return PomodoroDirective(
            source: ns.substring(with: match.range(at: 0)),
            workDuration: TimeInterval(workMinutes) * 60,
            breakDuration: TimeInterval(breakMinutes) * 60
        )
    }

    /// A Pomodoro directive takes over the app's one countdown slot outright:
    /// checked first, and when present a plain timer directive elsewhere in
    /// the same note is ignored rather than fought over. There is still only
    /// ever one countdown running anywhere — a fresh directive typed into
    /// *any* note silently takes the slot over from whatever was running
    /// before, by design (multiple independent, simultaneous timers is a
    /// bigger feature, tracked separately in BACKLOG.md).
    private func evaluateTimer(in text: String, noteID: UUID) {
        let isCode = CodeBlock.isCodeMode(text, keyword: codeKeyword)
        let known = knownCountdowns[noteID] ?? Countdowns()
        let current = isCode ? Countdowns() : countdowns(in: text)
        knownCountdowns[noteID] = current
        if !isCode, let cycle = Self.firstPomodoroDirective(in: text, keyword: pomodoroKeyword) {
            seenTimerSource[noteID] = nil
            switch current.change(from: known, first: \.firstPomodoro, counted: seenPomodoroSource[noteID], isUndo: isUndoing) {
            case .none: return
            case .stop:
                seenPomodoroSource[noteID] = cycle.source
                if activeTimerOwnerID == noteID, activePomodoroPhase != nil { stopCountdown() }
                return
            case .start: break
            }
            seenPomodoroSource[noteID] = cycle.source
            pomodoroCycle = cycle
            activePomodoroPhase = .work
            activeTimerEnd = Date().addingTimeInterval(cycle.workDuration)
            activeTimerOwnerID = noteID
            return
        }
        // No Pomodoro directive in this note right now. If this note used to
        // have one and it's the cycle actually running, editing it away
        // cancels the cycle — the same "remove the directive, it stops" rule
        // a plain timer already follows below.
        if seenPomodoroSource[noteID] != nil {
            seenPomodoroSource[noteID] = nil
            if activeTimerOwnerID == noteID, activePomodoroPhase != nil { stopCountdown() }
        }

        guard !isCode, let directive = Self.firstTimerDirective(in: text, keyword: timerKeyword) else {
            if seenTimerSource[noteID] != nil {
                seenTimerSource[noteID] = nil
                if activeTimerOwnerID == noteID, activePomodoroPhase == nil { stopCountdown() }
            }
            return
        }
        switch current.change(from: known, first: \.firstTimer, counted: seenTimerSource[noteID], isUndo: isUndoing) {
        case .none: return
        case .stop:
            seenTimerSource[noteID] = directive.source
            if activeTimerOwnerID == noteID, activePomodoroPhase == nil { stopCountdown() }
            return
        case .start: break
        }
        seenTimerSource[noteID] = directive.source
        activeTimerEnd = Date().addingTimeInterval(directive.duration)
        activePomodoroPhase = nil
        pomodoroCycle = nil
        activeTimerOwnerID = noteID
    }

    private func stopCountdown() {
        activeTimerEnd = nil
        activePomodoroPhase = nil
        pomodoroCycle = nil
        activeTimerOwnerID = nil
    }

    /// The timer and Pomodoro directives in one note, lowercased.
    private struct Countdowns {
        var counts: [String: Int] = [:]
        var firstTimer: String?
        var firstPomodoro: String?

        enum Change { case none, start, stop }

        func contains(_ source: String) -> Bool { counts[source.lowercased()] != nil }

        /// What an edit means for the countdown. Only a note's first directive
        /// starts one, and `counted` is the one that did, running or rung. It
        /// may since have been moved below another.
        func change(
            from old: Countdowns, first: KeyPath<Countdowns, String?>, counted: String?, isUndo: Bool
        ) -> Change {
            guard let now = self[keyPath: first], now != counted?.lowercased() else { return .none }
            guard let counted else { return .start }
            let before = old[keyPath: first]
            // Typed, rather than moved up from further down.
            let isNew = now != before && counts[now, default: 0] > old.counts[now, default: 0]
            if contains(counted) { return isNew && !isUndo ? .start : .none }
            if isNew { return .start }
            // Its line is gone. The next one starts if it was the first.
            return before == counted.lowercased() ? .start : .stop
        }
    }

    private func countdowns(in text: String) -> Countdowns {
        let text = CodeFence.masked(text)
        let ns = text as NSString
        var result = Countdowns()
        func add(_ regex: NSRegularExpression?, first: WritableKeyPath<Countdowns, String?>) {
            regex?.enumerateMatches(in: text, range: NSRange(location: 0, length: ns.length)) { match, _, _ in
                guard let match else { return }
                let source = ns.substring(with: match.range).lowercased()
                result.counts[source, default: 0] += 1
                if result[keyPath: first] == nil { result[keyPath: first] = source }
            }
        }
        add(Self.timerRegex(keyword: timerKeyword), first: \.firstTimer)
        add(Self.pomodoroRegex(keyword: pomodoroKeyword), first: \.firstPomodoro)
        return result
    }

    /// The directive being counted, or already rung, while it is still in the
    /// note, and otherwise the first one.
    private func counted(_ seen: String?, in countdowns: Countdowns, first: String?) -> String? {
        if let seen, countdowns.contains(seen) { return seen }
        return first
    }

    /// A deterministic identifier for a given note's directive text, so a
    /// pending notification can be cancelled without this app having kept
    /// anything else on disk about it — including one seeded from a
    /// previous session, whose identifier was never actually stored anywhere
    /// (see `seedIfNeeded`).
    ///
    /// Lowercased, so it is the same after the line's case changes, and after
    /// a relaunch that only sees the new case.
    private func reminderIdentifier(noteID: UUID, key: ReminderDirective.Key) -> String {
        "\(reminderIdentifierPrefix)\(noteID.uuidString)-\(key.folded)"
    }

    /// Unlike a timer or Pomodoro cycle, a reminder never contends for a
    /// shared slot: every distinct `remind` line found anywhere in any note
    /// gets its own pending system notification, and any number can be
    /// pending at once. This only ever schedules a source that wasn't
    /// already in `seenReminderSources`, and only ever cancels one that was
    /// there and no longer is — so retyping the exact same directive text
    /// (nothing changed) never touches the scheduler at all.
    private func evaluateReminders(in text: String, noteID: UUID) {
        let directives = ReminderDirective.directives(in: text, keyword: reminderKeyword, codeKeyword: codeKeyword)
        let current = Set(directives.map(\.key))
        let previous = seenReminderSources[noteID] ?? []

        cancelReminders(previous.subtracting(current), noteID: noteID)

        let added = directives.filter { !previous.contains($0.key) }
        if !added.isEmpty {
            let title = Note(text: text).title
            for directive in added {
                reminderScheduler.schedule(
                    identifier: reminderIdentifier(noteID: noteID, key: directive.key),
                    fireDate: directive.fireDate,
                    title: title == "Untitled note" ? "Reminder" : title,
                    body: directive.source
                )
                scheduledReminderDates[noteID, default: [:]][directive.key] = directive.fireDate
            }
            // A confirmation for whichever directive was just typed, so a
            // wrong time or date is obvious immediately rather than only at
            // the moment it fires. `added` almost always has exactly one
            // entry — someone typing a second `remind` line at the same
            // instant as a first is not a real case worth a fancier message
            // for.
            reminderConfirmation = added.count == 1
                ? "Reminder set for \(ReminderDirective.friendlyDescription(for: added[0].fireDate))"
                : "\(added.count) reminders set"
        }

        seenReminderSources[noteID] = current.isEmpty ? nil : current
    }

    /// The first time a note is displayed this session — navigated to,
    /// created, or jumped to from search — its existing directive text, if
    /// any, is recorded as already seen. Without this, switching to a note
    /// that already contains old directive text (typed in a previous
    /// session, or just sitting there unedited) would look like "a brand
    /// new directive" the next time *any* part of that note is edited, and
    /// spontaneously start counting down.
    private func seedIfNeeded(noteID: UUID, text: String) {
        guard !seededNoteIDs.contains(noteID) else { return }
        seededNoteIDs.insert(noteID)
        let isCode = CodeBlock.isCodeMode(text, keyword: codeKeyword)
        let current = isCode ? Countdowns() : countdowns(in: text)
        knownCountdowns[noteID] = current
        // A change of another keyword leaves a countdown running, and it need
        // not be the first one in the note.
        seenTimerSource[noteID] = isCode ? nil : counted(
            seenTimerSource[noteID], in: current, first: Self.firstTimerDirective(in: text, keyword: timerKeyword)?.source)
        seenPomodoroSource[noteID] = isCode ? nil : counted(
            seenPomodoroSource[noteID], in: current, first: Self.firstPomodoroDirective(in: text, keyword: pomodoroKeyword)?.source)
        // Deliberately not scheduled here, only recorded as already seen:
        // if this text came from a previous session, whatever it already
        // scheduled either already fired or is still pending with the OS
        // under the same deterministic identifier — either way, re-adding it
        // now would be redundant at best. See `evaluateReminders`.
        let sources = ReminderDirective.directives(in: text, keyword: reminderKeyword, codeKeyword: codeKeyword).map(\.key)
        seenReminderSources[noteID] = sources.isEmpty ? nil : Set(sources)
    }

    /// Re-parses every note's tracking after the keyword changes in
    /// Preferences — every previously-recorded "already seen" directive was
    /// matched under the old keyword and means nothing under the new one.
    /// A currently-running plain timer is cancelled too (its own keyword no
    /// longer necessarily matches what's in its note); a running Pomodoro
    /// cycle is left alone, since it's keyed on the separate Pomodoro
    /// keyword and this change doesn't touch it.
    func timerKeywordDidChange(to keyword: String) {
        timerKeyword = keyword
        if activePomodoroPhase == nil {
            activeTimerEnd = nil
            activeTimerOwnerID = nil
        }
        seenTimerSource.removeAll()
        seededNoteIDs.removeAll()
        if notes.indices.contains(currentIndex) {
            seedIfNeeded(noteID: notes[currentIndex].id, text: notes[currentIndex].text)
        }
    }

    /// Same rationale as `timerKeywordDidChange`, for the Pomodoro keyword: a
    /// running Pomodoro cycle is cancelled, a running plain timer is left
    /// alone.
    func pomodoroKeywordDidChange(to keyword: String) {
        pomodoroKeyword = keyword
        if activePomodoroPhase != nil {
            activeTimerEnd = nil
            activePomodoroPhase = nil
            pomodoroCycle = nil
            activeTimerOwnerID = nil
        }
        seenPomodoroSource.removeAll()
        seededNoteIDs.removeAll()
        if notes.indices.contains(currentIndex) {
            seedIfNeeded(noteID: notes[currentIndex].id, text: notes[currentIndex].text)
        }
    }

    /// Same rationale again, for the reminder keyword. Unlike the two
    /// above, there's no single running thing to cancel immediately — a
    /// reminder scheduled under the old keyword is only ever cancelled the
    /// next time *that specific note* is actually edited (`evaluateReminders`
    /// diffs against `seenReminderSources`, which this clears), since a note
    /// never revisited this session isn't tracked here at all yet to know
    /// what to cancel. A known limitation, not a silent gap: it means an
    /// old-keyword reminder in a note nobody reopens still fires on its
    /// original schedule after the keyword changes.
    func reminderKeywordDidChange(to keyword: String) {
        reminderKeyword = keyword
        seenReminderSources.removeAll()
        seededNoteIDs.removeAll()
        if notes.indices.contains(currentIndex) {
            seedIfNeeded(noteID: notes[currentIndex].id, text: notes[currentIndex].text)
        }
    }

    /// Which notes count as code can flip either way, so every "already
    /// seen" record is rebuilt under the new keyword, same as the others.
    /// Unlike them, a note whose classification flips to code under the new
    /// keyword can be the one actually holding the running countdown — so
    /// that has to be cancelled here too, the same as `timerKeywordDidChange`
    /// and `pomodoroKeywordDidChange` already do for their own keyword.
    func codeKeywordDidChange(to keyword: String) {
        codeKeyword = keyword
        if let ownerID = activeTimerOwnerID,
           let owner = notes.first(where: { $0.id == ownerID }),
           CodeBlock.isCodeMode(owner.text, keyword: codeKeyword) {
            activeTimerEnd = nil
            activePomodoroPhase = nil
            pomodoroCycle = nil
            activeTimerOwnerID = nil
        }
        // The timers seen stay: `seedIfNeeded` drops those a note that is now
        // code had.
        seenReminderSources.removeAll()
        seededNoteIDs.removeAll()
        if notes.indices.contains(currentIndex) {
            seedIfNeeded(noteID: notes[currentIndex].id, text: notes[currentIndex].text)
        }
    }

    /// Marks the running countdown as finished. A plain timer stops and
    /// releases ownership; a Pomodoro phase instead flips to the other half
    /// of its cycle and starts counting that down — work becomes break,
    /// break becomes the next work block — for as long as the directive
    /// stays in its note, keeping the same owner throughout. The owning
    /// note's `seenTimerSource`/`seenPomodoroSource` entry is left alone
    /// either way, so the fired directive's own text never resurrects it.
    func timerDidFire() {
        lastRang = Date()
        guard let phase = activePomodoroPhase, let cycle = pomodoroCycle else {
            activeTimerEnd = nil
            activeTimerOwnerID = nil
            return
        }
        let next: PomodoroPhase = phase == .work ? .rest : .work
        activePomodoroPhase = next
        activeTimerEnd = Date().addingTimeInterval(next == .work ? cycle.workDuration : cycle.breakDuration)
    }

    // MARK: - Persistence

    // MARK: - Recently Deleted

    /// Blank notes are skipped by `TrashStore.adding`: there is nothing in
    /// them to get back, and purging empty notes on navigation would
    /// otherwise fill the trash with nothing.
    /// False only when the note needed keeping and `trash.json` couldn't be
    /// written; the in-memory list is left as it was then.
    private func moveToTrash(_ note: Note, at index: Int, now: Date = Date()) -> Bool {
        let added = TrashStore.adding(note, at: index, now: now, to: trashedNotes)
        guard added != trashedNotes, !isUntouched(note) else { return true }
        let updated = TrashStore.purged(added, retention: trashRetention, now: now)
        guard trashStore.save(updated) else { return false }
        trashedNotes = updated
        return true
    }

    /// Puts a deleted note back where it was (or at the end, if the list has
    /// since shrunk) and makes it the current note. Identity, font and card
    /// height come back with it, so Apple Notes sync maps it onto the same
    /// note it was before.
    @discardableResult
    func restoreTrashed(id: UUID) -> Bool {
        guard let item = trashedNotes.first(where: { $0.id == id }) else { return false }
        let before = (notes, currentIndex)
        var list = notesMakingWay(for: item.note)
        let at: Int
        // A lone blank note is a placeholder, not something the user wrote;
        // replacing it keeps a restore from leaving an empty note behind.
        if list.count == 1, list[0].isBlank {
            list = [item.note]
            at = 0
        } else if let live = list.firstIndex(where: { $0.id == id }) {
            if list[live].text == item.note.text {
                // Already back (restored from a backup, say): just show it.
                at = live
            } else {
                // The same note with different text: both are kept, the
                // deleted version beside the live one as a note of its own.
                at = live + 1
                list.insert(item.note.duplicate(), at: at)
            }
        } else {
            at = min(max(0, item.originalIndex), list.count)
            list.insert(item.note, at: at)
        }
        // Whichever note has the pin, tie or date by now keeps it.
        notes = NoteClaims.oneOfEach(list, before: notes)
        currentIndex = at
        // The Recently Deleted copy goes only once the notes file has the note.
        guard flush() else {
            (notes, currentIndex) = before
            return false
        }
        trashedNotes = TrashStore.removing(id: id, from: trashedNotes)
        trashStore.save(trashedNotes)
        return true
    }

    /// Dated copies in `Backups/` that can be restored, newest first.
    func availableBackups() -> [NoteStore.Backup] { store.backups() }

    /// Replaces every note with `backup`'s, after saving the current notes as
    /// a pre-restore backup (so this is undoable from the same list). Running
    /// timers and reminders belong to notes that may no longer exist, so they
    /// are cleared, the same as deleting those notes would.
    @discardableResult
    func restoreBackup(_ backup: NoteStore.Backup) -> Bool {
        // Anything changed on disk and not yet seen here has to be in the
        // pre-restore copy as well, and with no folder there is nothing to
        // restore into.
        guard checkForExternalChanges() else { return false }
        pendingSave?.cancel()
        guard let restored = try? store.restore(backup, replacing: savedNotes) else { return false }
        for note in notes { forgetTimerState(for: note.id) }
        // The files of notes the backup does not have. Their text is in the
        // copy that was just made.
        pendingDeletions.formUnion(Set(notes.map(\.id)).subtracting(restored.map(\.id)))
        notes = NoteClaims.oneOfEach(restored)
        currentIndex = max(0, notes.count - 1)
        flush()
        return true
    }

    /// Permanently removes everything in Recently Deleted.
    func emptyTrash() {
        trashedNotes = []
        trashStore.save(trashedNotes)
    }

    /// Drops what has outlived `trashRetention`. Cheap enough to call often.
    func purgeTrash(now: Date = Date()) {
        let purged = TrashStore.purged(trashedNotes, retention: trashRetention, now: now)
        guard purged != trashedNotes else { return }
        trashedNotes = purged
        trashStore.save(trashedNotes)
    }

    /// Drops blank notes without disturbing which note the user is looking at.
    ///
    /// The old `saveNotes()` computed a filtered array and then saved the
    /// unfiltered one, so purging never actually happened. Purging now runs on
    /// navigation and quit rather than on every keystroke, since purging mid-typing
    /// would delete the very note being written.
    private func purgeEmptyNotesPreservingCurrent() {
        forgetFiles(ofBlankNotesExcept: currentNoteID.map { [$0] } ?? [])
        let current = currentText
        var kept: [Note] = []
        var newIndex = 0
        for (i, note) in notes.enumerated() {
            if !hasNothingToKeep(note) || i == currentIndex {
                if i == currentIndex { newIndex = kept.count }
                kept.append(note)
            }
        }
        if kept.isEmpty {
            kept = [Note()]
            newIndex = 0
        }
        notes = kept
        currentIndex = min(newIndex, kept.count - 1)
        _ = current
    }

    /// Clearing a note and moving on discards it, as it always has. Its file
    /// has to be named here: the folder keeps every file it was not told to
    /// remove.
    private func forgetFiles(ofBlankNotesExcept kept: Set<UUID>) {
        for note in notes where hasNothingToKeep(note) && !kept.contains(note.id) { pendingDeletions.insert(note.id) }
    }

    private func scheduleSave() {
        pendingSave?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingSave = nil
            self.writeNotes()
            self.onPersist?(self.savedNotes)
        }
        pendingSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + saveDebounce, execute: work)
    }

    /// Called after every write, so external sync can follow the same rhythm.
    var onPersist: (([Note]) -> Void)?

    /// Writes immediately, cancelling any debounced save. Called on navigation
    /// and on app termination.
    /// False when the notes file couldn't be written.
    @discardableResult
    func flush() -> Bool {
        pendingSave?.cancel()
        pendingSave = nil
        let saved = writeNotes()
        onPersist?(savedNotes)
        return saved
    }

    // MARK: - The notes folder

    /// Notes whose file name may still follow their title.
    private var beingWritten: Set<UUID> { Set([currentNoteID, lastEditedID].compactMap { $0 }) }

    @discardableResult
    private func writeNotes() -> Bool {
        pendingDeletions.subtract(notes.map(\.id))
        let outcome = store.persist(savedNotes, deleting: pendingDeletions, editing: beingWritten)
        if outcome.isAvailable { pendingDeletions = [] }
        take(outcome)
        return outcome.saved
    }

    /// Looks for notes changed, added, renamed or removed outside Jot and
    /// shows them. Called when Jot becomes active and by the folder watcher.
    /// False when the folder cannot be read; the notes in memory stay.
    @discardableResult
    func checkForExternalChanges() -> Bool {
        pendingCheck?.cancel()
        pendingCheck = nil
        let outcome = store.check(savedNotes, editing: beingWritten)
        take(outcome)
        if outcome.notes != nil { onPersist?(savedNotes) }
        if outcome.needsRecheck {
            let work = DispatchWorkItem { [weak self] in _ = self?.checkForExternalChanges() }
            pendingCheck = work
            let wait = outcome.downloading.isEmpty ? NoteLibrary.missingGrace + 0.1 : 5
            DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: work)
        }
        return outcome.isAvailable
    }

    /// Checks as soon as something else changes the folder. Called once by the
    /// app; not from `init`, so that tests and tools do not start it.
    func watchNotesFolder() {
        watcher = store.notesFolder.flatMap { folder in
            FolderWatcher(folder: folder) { [weak self] in self?.checkForExternalChanges() }
        }
    }

    var notesFolder: URL? { store.notesFolder }

    /// The file a note is in, for Reveal in Finder. Nil for a blank note.
    func fileURL(ofNoteWithID id: UUID) -> URL? { store.fileURL(of: id) }

    /// "Rename File to Match Title". Returns the file's name afterwards, or nil
    /// when it could not be renamed.
    @discardableResult
    func renameFileToMatchTitle(noteID id: UUID) -> String? {
        flush()
        guard let note = notes.first(where: { $0.id == id }) else { return nil }
        return store.renameFileToMatchTitle(of: note, in: notes)
    }

    /// "Move Notes Folder…": copies everything to `folder`, checks the copy and
    /// uses it. The old folder stays as it was. Throws an error fit to show,
    /// with nothing changed.
    func moveNotesFolder(to folder: URL) throws {
        flush()
        try adoptFolder { try store.moveNotesFolder(to: folder, notes: savedNotes) }
    }

    /// Opens a folder of notes where it is, without copying into it: for a
    /// folder that was moved in Finder.
    func useNotesFolder(at folder: URL) throws {
        flush()
        try adoptFolder { try store.useNotesFolder(at: folder, notes: savedNotes) }
    }

    private func adoptFolder(_ open: () throws -> [Note]) throws {
        var list = try open()
        // A blank note has no file and so is not in the new folder, but it can
        // be the one on screen.
        if let id = currentNoteID, let current = notes.first(where: { $0.id == id }), hasNothingToKeep(current),
           !list.contains(where: { $0.id == id }), !list.allSatisfy(\.isBlank) {
            list.append(current)
        }
        replaceNotes(with: list)
        noteStorageProblem()
        if watcher != nil { watchNotesFolder() }
        onPersist?(savedNotes)
    }

    private func take(_ outcome: NoteLibrary.Outcome) {
        noteStorageProblem()
        guard let list = outcome.notes else { return }
        for note in outcome.removed { forgetTimerState(for: note.id) }
        // What is being typed stays on screen. The note keeps the version from
        // disk, and Jot's version is now the copy.
        var shown = currentNoteID
        if let id = shown, let copy = outcome.conflicts[id] {
            viewStates.carryOn(from: id, as: copy)
            shown = copy
        }
        if let id = lastEditedID, let copy = outcome.conflicts[id] { lastEditedID = copy }
        replaceNotes(with: list, showing: shown)
        let scheduled = scheduledReminderDates
        for id in outcome.updated.union(outcome.conflicts.values) {
            if let note = notes.first(where: { $0.id == id }) { textArrived(in: note) }
        }
        moveReminders(scheduled, to: outcome.conflicts)
    }

    /// A reminder whose line went from a note to the copy kept of Jot's
    /// version goes with it. `scheduled` is from before the text arrived, and
    /// `copies` is original → copy.
    private func moveReminders(_ scheduled: [UUID: [ReminderDirective.Key: Date]], to copies: [UUID: UUID]) {
        for (id, copy) in copies {
            guard let title = notes.first(where: { $0.id == copy })?.title else { continue }
            for (key, date) in scheduled[id] ?? [:]
            where date > Date() && seenReminderSources[id]?.contains(key) != true
                && seenReminderSources[copy]?.contains(key) == true {
                reminderScheduler.schedule(
                    identifier: reminderIdentifier(noteID: copy, key: key), fireDate: date, title: title, body: key.source)
                scheduledReminderDates[copy, default: [:]][key] = date
            }
        }
    }

    private func replaceNotes(with list: [Note], showing id: UUID? = nil) {
        var shown = id ?? currentNoteID
        let fallback = currentIndex
        var list = list
        for note in notes where isUntouched(note) {
            guard let at = list.firstIndex(where: { $0.id == note.id }) else { continue }
            if let written = list.first(where: { $0.id != note.id && $0.daily == note.daily }) {
                // That day's note has come from somewhere else, and this one
                // has nothing in it.
                if shown == note.id { shown = written.id }
                list.remove(at: at)
            } else {
                // Saved as a blank note, and still a heading on screen.
                list[at].text = note.text
            }
        }
        let settled = NoteClaims.oneOfEach(list, before: notes)
        if settled != list { scheduleSave() }
        notes = settled.isEmpty ? [Note()] : settled
        currentIndex = notes.firstIndex { $0.id == shown } ?? min(max(0, fallback), notes.count - 1)
    }

    /// Text that came from a file is not something just typed: a countdown or
    /// reminder in it does not start, the same as when Jot opens. One whose
    /// line is no longer there does stop.
    private func textArrived(in note: Note) {
        let isCode = CodeBlock.isCodeMode(note.text, keyword: codeKeyword)
        let timer = isCode ? nil : Self.firstTimerDirective(in: note.text, keyword: timerKeyword)?.source
        let pomodoro = isCode ? nil : Self.firstPomodoroDirective(in: note.text, keyword: pomodoroKeyword)?.source
        let current = isCode ? Countdowns() : countdowns(in: note.text)
        knownCountdowns[note.id] = current
        let counting = activePomodoroPhase != nil ? seenPomodoroSource[note.id] : seenTimerSource[note.id]
        if activeTimerOwnerID == note.id, counting.map(current.contains) != true { stopCountdown() }
        seenTimerSource[note.id] = counted(seenTimerSource[note.id], in: current, first: timer)
        seenPomodoroSource[note.id] = counted(seenPomodoroSource[note.id], in: current, first: pomodoro)
        let reminders = Set(ReminderDirective.directives(in: note.text, keyword: reminderKeyword, codeKeyword: codeKeyword).map(\.key))
        cancelReminders((seenReminderSources[note.id] ?? []).subtracting(reminders), noteID: note.id)
        seenReminderSources[note.id] = reminders.isEmpty ? nil : reminders
        seededNoteIDs.insert(note.id)
    }

    // MARK: - Apple Notes

    /// Makes the changes two-way sync asks for, and saves before returning:
    /// sync records what it did straight after, and must not remember a change
    /// that never reached the disk. Returns the notes changed or added, none
    /// if the save failed. The changes stay in the list then, like anything
    /// typed, and the next sync finds both sides the same.
    ///
    /// A note whose file turns out to have changed as well is left out: the
    /// file wins, the text from Notes is kept as a copy, and the next sync
    /// looks at that note again.
    func applySyncEdits(_ edits: [JotNotesEdit]) -> Set<UUID> {
        var list = notes
        let applied = JotNotesEdit.apply(edits, to: &list)
        guard !applied.isEmpty else { return [] }
        let made = edits.filter { applied.contains($0.note) }
        let scheduled = scheduledReminderDates

        let shown = currentNoteID
        notes = list
        currentIndex = notes.firstIndex { $0.id == shown } ?? min(currentIndex, notes.count - 1)
        let copies = Dictionary(made.compactMap { edit in edit.conflictCopy.map { (edit.note, $0.id) } },
                                uniquingKeysWith: { _, last in last })
        for id in applied.union(copies.values) {
            if let note = notes.first(where: { $0.id == id }) { textArrived(in: note) }
        }
        moveReminders(scheduled, to: copies)

        guard flush() else { return [] }
        let texts = Dictionary(made.map { ($0.note, $0.text) }, uniquingKeysWith: { _, last in last })
        return Set(notes.filter { applied.contains($0.id) && texts[$0.id] == $0.text }.map(\.id))
    }

    /// Publishes a problem once, when it appears, so that closing the banner
    /// is not undone by the next save.
    private func noteStorageProblem() {
        guard store.problem != lastProblem else { return }
        lastProblem = store.problem
        if let problem = store.problem {
            storageProblem = problem
        } else if storageProblem?.isOngoing == true {
            storageProblem = nil
        }
    }

    /// Purge and write. Called when the app is quitting.
    func flushForTermination() {
        purgeEmptyNotesPreservingCurrent()
        flush()
        store.refreshBackup(of: savedNotes)
    }
}
