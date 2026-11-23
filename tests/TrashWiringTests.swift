import Foundation

// NotesManager's side of Recently Deleted: deleting moves a note into the
// trash, restoring brings it back intact, and nothing leaks between a test
// store's directory and the real one.

func runTrashWiringTests() {

    suite("deleting a note with text moves it to Recently Deleted") {
        let m = makeManager(seed: ["alpha", "beta", "gamma"])
        let beta = m.notes[1]
        m.deleteNote(at: 1)
        equal(m.notes.map(\.text), ["alpha", "gamma"], "the note left the list")
        equal(m.trashedNotes.count, 1, "one note in the trash")
        equal(m.trashedNotes.first?.note, beta, "the trashed note is identical, id included")
        equal(m.trashedNotes.first?.originalIndex, 1, "its position is remembered")
    }

    suite("the trash is persisted beside the notes file, and reloads") {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("jot-trashwire-\(UUID().uuidString)")
            .appendingPathComponent("notes.json")
        let store = NoteStore(fileURL: url, allowsLegacyMigration: false)
        store.save([Note(text: "keep"), Note(text: "toss")])
        let m = NotesManager(store: store, saveDebounce: 0, reminderScheduler: SpyReminderScheduler())
        m.deleteNote(at: 1)
        let trashURL = url.deletingLastPathComponent().appendingPathComponent("trash.json")
        check(FileManager.default.fileExists(atPath: trashURL.path), "trash.json is written next to notes.json")
        let again = NotesManager(store: store, saveDebounce: 0, reminderScheduler: SpyReminderScheduler())
        equal(again.trashedNotes.map(\.note.text), ["toss"], "a relaunch still has it")
    }

    suite("blank notes never reach the trash") {
        let m = makeManager(seed: ["text", "   "])
        m.deleteNote(at: 1)
        check(m.trashedNotes.isEmpty, "a whitespace-only note is just dropped")
    }

    suite("deleting the last remaining note trashes its text before blanking it") {
        let m = makeManager(seed: ["only one"])
        m.deleteNote(at: 0)
        equal(m.notes.count, 1, "the model still has a note to address")
        equal(m.notes[0].text, "", "and it is blank")
        equal(m.trashedNotes.map(\.note.text), ["only one"], "the text is recoverable")
    }

    suite("restore puts the note back at its old position and shows it") {
        let m = makeManager(seed: ["a", "b", "c"])
        let id = m.notes[1].id
        m.deleteNote(at: 1)
        check(m.restoreTrashed(id: id), "restore reports success")
        equal(m.notes.map(\.text), ["a", "b", "c"], "back in its slot")
        equal(m.currentIndex, 1, "and current")
        check(m.trashedNotes.isEmpty, "and gone from the trash")
        check(!m.restoreTrashed(id: id), "a second restore of the same id is refused")
    }

    suite("restore clamps a stale position and replaces a lone blank placeholder") {
        let m = makeManager(seed: ["a", "b", "c", "d"])
        let id = m.notes[3].id
        m.deleteNote(at: 3)
        m.deleteNote(at: 2)
        m.deleteNote(at: 1)
        check(m.restoreTrashed(id: id), "restore works")
        equal(m.notes.map(\.text), ["a", "d"], "index 3 no longer exists, so it goes to the end")

        let solo = makeManager(seed: ["last"])
        let soloID = solo.notes[0].id
        solo.deleteNote(at: 0)
        solo.restoreTrashed(id: soloID)
        equal(solo.notes.map(\.text), ["last"], "the blank placeholder is replaced, not kept beside it")
    }

    suite("retention purges old items; empty clears everything") {
        let m = makeManager(seed: ["one", "two", "three"])
        m.deleteNote(at: 2)
        m.deleteNote(at: 1)
        m.purgeTrash(now: Date().addingTimeInterval(31 * 86_400))
        check(m.trashedNotes.isEmpty, "a month and a day later, the 30-day default has purged both")

        let n = makeManager(seed: ["x", "y"])
        n.trashRetention = .never
        n.deleteNote(at: 1)
        n.purgeTrash(now: Date().addingTimeInterval(3650 * 86_400))
        equal(n.trashedNotes.count, 1, "never keeps it")
        n.emptyTrash()
        check(n.trashedNotes.isEmpty, "empty clears it")
    }
}
