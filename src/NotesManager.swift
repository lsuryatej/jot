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
            seedIfNeeded(noteID: notes[currentIndex].id, text: notes[currentIndex].text)
        }
    }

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
    /// Reminders have no shared slot to fight over — any number can be
    /// pending at once, across any number of notes — so this tracks a *set*
    /// of directive-source strings per note rather than one. A source
    /// present here is believed to already have a pending system
    /// notification, whether scheduled this session or seeded from a note
    /// that already contained the text when first displayed (see
    /// `seedIfNeeded`); a source that drops out of this set on the next
    /// evaluation had its directive edited or deleted, and its notification
    /// is cancelled to match.
    private var seenReminderSources: [UUID: Set<String>] = [:]
    /// When each reminder this session scheduled is due, per note and
    /// source. Only so that undoing a note's deletion can put back exactly
    /// the notifications deleting it cancelled: re-parsing "remind in 10
    /// minutes" at undo time would move it, and "remind 3pm" after 3pm
    /// would roll it to tomorrow.
    private var scheduledReminderDates: [UUID: [String: Date]] = [:]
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

    private let store: NoteStore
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
        self.notes = store.load()
        self.trashedNotes = self.trashStore.load()
        self.currentIndex = max(0, notes.count - 1)
        // `currentIndex`'s didSet is not guaranteed to fire for this same
        // assignment (property observers on a `@Published` value set during
        // this class's own `init` are not reliable — see the font-size
        // clamp bug in `SettingsManager.init` for the same lesson learned
        // the hard way), so the initial note is seeded explicitly here too.
        // `seedIfNeeded` is idempotent, so this never double-seeds.
        if notes.indices.contains(currentIndex) {
            seedIfNeeded(noteID: notes[currentIndex].id, text: notes[currentIndex].text)
        }
        purgeTrash()
    }

    // MARK: - Text

    var currentText: String {
        get { notes.indices.contains(currentIndex) ? notes[currentIndex].text : "" }
        set {
            guard notes.indices.contains(currentIndex) else { return }
            let id = notes[currentIndex].id
            notes[currentIndex].text = newValue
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
        let pendingReminders: [String: Date]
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
        guard notes.count > 1 else {
            // Never leave the model with nothing to address. The blank note
            // left behind gets an id of its own: keeping the deleted one's
            // made the next thing written there share it, and deleting that
            // too replaced the first note in Recently Deleted.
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
        let position: Int
        if let existing = notes.firstIndex(where: { $0.id == note.id }), notes[existing].text.isEmpty {
            // The cleared only-note, still there and still empty: refill it.
            notes[existing] = note
            position = existing
        } else if deleted.wasCleared, notes.count == 1, notes[0].text.isEmpty {
            // The blank that replaced it, untouched since: the note takes its
            // place rather than landing beside an empty one.
            notes[0] = note
            position = 0
        } else {
            if notes.contains(where: { $0.id == note.id }) {
                // The cleared note has been written in since. Its new text is
                // not the undo's to overwrite, so the old content comes back
                // beside it as a note of its own.
                note = Note(text: note.text, fontName: note.fontName, fontSize: note.fontSize, cardHeight: note.cardHeight)
            }
            position = min(deleted.index, notes.count)
            notes.insert(note, at: position)
        }
        // Lands on the restored note, and `currentIndex`'s didSet seeds its
        // directives as already seen: a countdown the delete stopped stays
        // stopped rather than starting again from the top.
        currentIndex = position
        // The reminders the delete cancelled, put back exactly as they were.
        let now = Date()
        let title = note.title == "Untitled note" ? "Reminder" : note.title
        for (source, fireDate) in deleted.pendingReminders where fireDate > now {
            reminderScheduler.schedule(
                identifier: reminderIdentifier(noteID: note.id, source: source),
                fireDate: fireDate,
                title: title,
                body: source
            )
            scheduledReminderDates[note.id, default: [:]][source] = fireDate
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
        seededNoteIDs.remove(noteID)
        forgetReminderState(for: noteID)
    }

    /// Cancels every pending reminder notification belonging to `noteID`.
    /// Unlike the timer's single slot, there is no "owner" check needed here
    /// — every source this note ever had a reminder for is tracked in
    /// `seenReminderSources`, whether it was scheduled this session or
    /// merely seeded from text a previous session already scheduled.
    private func forgetReminderState(for noteID: UUID) {
        scheduledReminderDates[noteID] = nil
        guard let sources = seenReminderSources[noteID], !sources.isEmpty else {
            seenReminderSources[noteID] = nil
            return
        }
        reminderScheduler.cancel(identifiers: sources.map { reminderIdentifier(noteID: noteID, source: $0) })
        seenReminderSources[noteID] = nil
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
        notes.removeAll { $0.isBlank && $0.id != currentID && $0.id != id }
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
        if !isCode, let cycle = Self.firstPomodoroDirective(in: text, keyword: pomodoroKeyword) {
            seenTimerSource[noteID] = nil
            // Already running, or already fired, this exact directive.
            guard cycle.source != seenPomodoroSource[noteID] else { return }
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
            if activeTimerOwnerID == noteID, activePomodoroPhase != nil {
                activeTimerEnd = nil
                activePomodoroPhase = nil
                pomodoroCycle = nil
                activeTimerOwnerID = nil
            }
        }

        guard !isCode, let directive = Self.firstTimerDirective(in: text, keyword: timerKeyword) else {
            if seenTimerSource[noteID] != nil {
                seenTimerSource[noteID] = nil
                if activeTimerOwnerID == noteID, activePomodoroPhase == nil {
                    activeTimerEnd = nil
                    activeTimerOwnerID = nil
                }
            }
            return
        }
        // Already running, or already fired, for this exact directive.
        guard directive.source != seenTimerSource[noteID] else { return }
        seenTimerSource[noteID] = directive.source
        activeTimerEnd = Date().addingTimeInterval(directive.duration)
        activePomodoroPhase = nil
        pomodoroCycle = nil
        activeTimerOwnerID = noteID
    }

    /// A deterministic identifier for a given note's directive text, so a
    /// pending notification can be cancelled without this app having kept
    /// anything else on disk about it — including one seeded from a
    /// previous session, whose identifier was never actually stored anywhere
    /// (see `seedIfNeeded`).
    private func reminderIdentifier(noteID: UUID, source: String) -> String {
        "\(reminderIdentifierPrefix)\(noteID.uuidString)-\(source)"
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
        let currentSources = Set(directives.map(\.source))
        let previousSources = seenReminderSources[noteID] ?? []

        let removed = previousSources.subtracting(currentSources)
        if !removed.isEmpty {
            reminderScheduler.cancel(identifiers: removed.map { reminderIdentifier(noteID: noteID, source: $0) })
            for source in removed { scheduledReminderDates[noteID]?[source] = nil }
        }

        let added = directives.filter { !previousSources.contains($0.source) }
        if !added.isEmpty {
            let title = Note(text: text).title
            for directive in added {
                reminderScheduler.schedule(
                    identifier: reminderIdentifier(noteID: noteID, source: directive.source),
                    fireDate: directive.fireDate,
                    title: title == "Untitled note" ? "Reminder" : title,
                    body: directive.source
                )
                scheduledReminderDates[noteID, default: [:]][directive.source] = directive.fireDate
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

        seenReminderSources[noteID] = currentSources.isEmpty ? nil : currentSources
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
        seenTimerSource[noteID] = isCode ? nil : Self.firstTimerDirective(in: text, keyword: timerKeyword)?.source
        seenPomodoroSource[noteID] = isCode ? nil : Self.firstPomodoroDirective(in: text, keyword: pomodoroKeyword)?.source
        // Deliberately not scheduled here, only recorded as already seen:
        // if this text came from a previous session, whatever it already
        // scheduled either already fired or is still pending with the OS
        // under the same deterministic identifier — either way, re-adding it
        // now would be redundant at best. See `evaluateReminders`.
        let sources = ReminderDirective.directives(in: text, keyword: reminderKeyword, codeKeyword: codeKeyword).map(\.source)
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
        seenTimerSource.removeAll()
        seenPomodoroSource.removeAll()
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
        guard added != trashedNotes else { return true }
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
        // A lone blank note is a placeholder, not something the user wrote;
        // replacing it keeps a restore from leaving an empty note behind.
        if notes.count == 1, notes[0].isBlank {
            notes = [item.note]
            currentIndex = 0
        } else if let live = notes.firstIndex(where: { $0.id == id }) {
            if notes[live].text == item.note.text {
                // Already back (restored from a backup, say): just show it.
                currentIndex = live
            } else {
                // The same note with different text: both are kept, the
                // deleted version beside the live one as a note of its own.
                let copy = Note(text: item.note.text, fontName: item.note.fontName,
                                fontSize: item.note.fontSize, cardHeight: item.note.cardHeight)
                let at = min(live + 1, notes.count)
                notes.insert(copy, at: at)
                currentIndex = at
            }
        } else {
            let at = min(max(0, item.originalIndex), notes.count)
            notes.insert(item.note, at: at)
            currentIndex = at
        }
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
        pendingSave?.cancel()
        guard let restored = try? store.restore(backup, replacing: notes) else { return false }
        for note in notes { forgetTimerState(for: note.id) }
        notes = restored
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
        let current = currentText
        var kept: [Note] = []
        var newIndex = 0
        for (i, note) in notes.enumerated() {
            if !note.isBlank || i == currentIndex {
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

    private func scheduleSave() {
        pendingSave?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.store.save(self.notes)
            self.onPersist?(self.notes)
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
        let saved = store.save(notes)
        onPersist?(notes)
        return saved
    }

    /// Purge and write. Called when the app is quitting.
    func flushForTermination() {
        purgeEmptyNotesPreservingCurrent()
        flush()
    }
}
