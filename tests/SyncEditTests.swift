import Foundation

// What two-way Apple Notes sync asks of the list. The rules for what to ask
// are tested in AppleNotesSyncTests; this is carrying it out.

func runSyncEditTests() {
    func texts(_ base: URL) -> [String] { managerOver(base).notes.map(\.text) }
    func seeded(_ base: URL, _ all: [String], reminders: ReminderScheduling = SpyReminderScheduler()) -> NotesManager {
        let store = NoteStore(fileURL: base.appendingPathComponent("notes.json"), allowsLegacyMigration: false)
        store.save(all.map { Note(text: $0) })
        return managerOver(base, reminders: reminders)
    }

    suite("sync edits are made and on disk before it is told so") {
        withScratchFolder { base in
            let m = seeded(base, ["a", "b", "c"])
            m.setPin(1, forNoteWithID: m.notes[0].id)
            m.currentIndex = 1
            let ids = m.notes.map(\.id), new = UUID()
            let copy = Note(text: "Conflict: a\n\na")
            let applied = m.applySyncEdits([
                JotNotesEdit(note: ids[0], text: "a, there", replacing: "a", conflictCopy: copy),
                JotNotesEdit(note: ids[2], text: "c, there", replacing: "c, before I typed"),
                JotNotesEdit(note: new, text: "from Notes"),
            ])
            equal(applied, [ids[0], new], "all but the one typed in since")
            equal(m.texts, ["a, there", copy.text, "b", "c", "from Notes"], "in the list")
            equal(texts(base), m.texts, "and on disk already")
            equal(m.currentNoteID, ids[1], "with the same note on screen")
            equal(m.notes.map(\.pin), [1, nil, nil, nil, nil], "the original keeps its pin")
            equal(m.applySyncEdits([]), [], "nothing to do")
        }
    }

    suite("sync edits: directives that arrive do not start") {
        withScratchFolder { base in
            let spy = SpyReminderScheduler()
            let m = seeded(base, ["a", "b"], reminders: spy)
            let a = m.notes[0].id
            let applied = m.applySyncEdits([
                JotNotesEdit(note: a, text: "a\n5m timer\nremind in 10 minutes", replacing: "a"),
                JotNotesEdit(note: UUID(), text: "new\npomodoro 25/5\nremind in 20 minutes"),
            ])
            equal(applied.count, 2, "both made")
            m.goToNote(id: a)
            m.currentText += "\nmore"
            m.setText(m.text(at: 2) + "\nmore", at: 2)
            check(m.activeTimerEnd == nil, "no countdown, even after typing")
            equal(spy.scheduled.count, 0, "no reminder")
        }
    }

    suite("sync edits: a reminder goes with the line it came from") {
        withScratchFolder { base in
            let spy = SpyReminderScheduler()
            let m = seeded(base, ["a"], reminders: spy)
            m.currentText = "a\n5m timer\nremind in 10 minutes"
            let first = spy.scheduled[0]
            let copy = Note(text: "Conflict: a\n\n" + m.currentText)
            _ = m.applySyncEdits([
                JotNotesEdit(note: m.notes[0].id, text: "a, there", replacing: m.currentText, conflictCopy: copy)
            ])
            equal(spy.cancelled, [first.identifier], "off the note that lost it")
            equal(spy.scheduled.count, 2, "and onto the copy")
            equal(spy.scheduled.last?.fireDate, first.fireDate, "for the same time")
            check(spy.scheduled.last?.identifier.contains(copy.id.uuidString) == true, "under the copy's name")
            check(m.activeTimerEnd == nil, "a countdown whose line has gone stops")
        }
    }

    suite("sync edits that cannot be saved are not reported as made") {
        withScratchFolder { base in
            let m = seeded(base, ["a"])
            let folder = base.appendingPathComponent("Notes")
            chmod(folder.path, 0o555)
            chmod(folder.appendingPathComponent(".jot").path, 0o555)
            let edit = JotNotesEdit(note: m.notes[0].id, text: "a, there", replacing: "a")
            equal(m.applySyncEdits([edit]), [], "nothing was saved")
            equal(contents(folder.appendingPathComponent("a.md")), "a", "indeed")
            chmod(folder.path, 0o755)
            chmod(folder.appendingPathComponent(".jot").path, 0o755)
            check(m.flush(), "once it can be")
            equal(contents(folder.appendingPathComponent("a.md")), "a, there", "it is")
        }
    }

    suite("sync edits: a file changed elsewhere at the same moment") {
        withScratchFolder { base in
            let m = seeded(base, ["a"])
            overwrite(base.appendingPathComponent("Notes/a.md"), "a, in Obsidian")
            let edit = JotNotesEdit(note: m.notes[0].id, text: "a, in Notes", replacing: "a")
            equal(m.applySyncEdits([edit]), [], "is left for the next sync")
            equal(m.texts, ["a, in Obsidian", "a, in Notes"], "with both texts kept")
        }
    }

    suite("sync edits leave an untouched daily note on screen") {
        withScratchFolder { base in
            let m = seeded(base, ["a"])
            let today = m.openDailyNote()
            let heading = m.currentText
            equal(m.applySyncEdits([JotNotesEdit(note: UUID(), text: "from Notes")]).count, 1, "made")
            check(m.currentNoteID == today && m.currentText == heading, "still there")
        }
    }
}
