import Foundation

// Cmd+1 to 9, and the rule that a pin, a tie and a day belong to one note each.

/// A manager over `base`, saving only when told to.
func managerOver(_ base: URL, reminders: ReminderScheduling = SpyReminderScheduler()) -> NotesManager {
    NotesManager(store: NoteStore(fileURL: base.appendingPathComponent("notes.json"), allowsLegacyMigration: false),
                 saveDebounce: 60, reminderScheduler: reminders)
}

func runPinnedNotesTests() {
    let safari = NoteContext(kind: .app, value: "com.apple.Safari", label: "Safari")
    let github = NoteContext(kind: .website, value: "github.com", label: "github.com")

    suite("pinning: one number a note, one note a number") {
        let a = Note(text: "a", pin: 1), b = Note(text: "b", pin: 2), c = Note(text: "c")
        let notes = [a, b, c]
        equal(PinnedNotes.pinning(1, to: c.id, in: notes)?.map(\.pin), [nil, 2, 1], "a taken number moves")
        equal(PinnedNotes.pinning(3, to: a.id, in: notes)?.map(\.pin), [3, 2, nil], "a new number replaces the old")
        equal(PinnedNotes.pinning(2, to: a.id, in: notes)?.map(\.pin), [2, nil, nil], "both at once")
        equal(PinnedNotes.pinning(1, to: a.id, in: notes), notes, "pinning again changes nothing")
        equal(PinnedNotes.pinning(1, to: UUID(), in: notes), nil, "not a note")
        equal([0, 10, -1].compactMap { PinnedNotes.pinning($0, to: a.id, in: notes) }.count, 0, "not a number")
        equal(PinnedNotes.note(for: 2, in: notes)?.id, b.id, "found by number")
        equal(PinnedNotes.note(for: 9, in: notes), nil, "nothing there")
        equal(PinnedNotes.note(for: 12, in: [Note(text: "x", pin: 12)]), nil, "nor under a number there is no key for")
    }

    suite("a pin, a tie and a day belong to one note each") {
        let one = Note(text: "one", pin: 1, context: github, daily: "2026-12-24")
        let shouting = NoteContext(kind: .website, value: "www.GitHub.com", label: "GitHub")
        let two = Note(text: "two", pin: 1, context: shouting, daily: "2026-12-24")
        let first = NoteClaims.oneOfEach([one, two])
        equal(first, [one, Note(id: two.id, text: "two")], "the first in the list keeps them, however the tie is spelled")
        equal(NoteClaims.oneOfEach([one, two], before: [two]), [Note(id: one.id, text: "one"), two],
              "unless the other had them already")
        let other = Note(text: "two", pin: 2, context: safari, daily: "2026-12-25")
        equal(NoteClaims.oneOfEach([one, other]), [one, other], "different ones are left alone")
    }

    suite("pins are saved, and do not move notes") {
        withScratchFolder { base in
            let m = managerOver(base)
            m.currentText = "a"
            m.addNewNote()
            m.currentText = "b"
            m.addNewNote()
            m.currentText = "c"
            let ids = m.notes.map(\.id)
            check(m.setPin(1, forNoteWithID: ids[2]), "pinned")
            check(m.setPin(1, forNoteWithID: ids[0]), "and moved to another note")
            check(!m.setPin(10, forNoteWithID: ids[0]), "there is no tenth")
            equal(m.notes.map(\.id), ids, "same order")
            equal(m.currentNoteID, ids[2], "same note on screen")
            m.flush()
            equal(managerOver(base).notes.map(\.pin), [1, nil, nil], "still there after a relaunch")

            check(m.goToPin(1), "Cmd+1")
            equal(m.currentText, "a", "shows it")
            check(m.goToPin(1), "again is fine")
            check(!m.goToPin(2), "Cmd+2 has nothing")
            equal(m.currentText, "a", "and goes nowhere")
            m.unpin(noteWithID: ids[0])
            m.flush()
            equal(managerOver(base).notes.map(\.pin), [nil, nil, nil], "unpinned")
        }
    }

    suite("a deleted note frees its number and gets it back if it can") {
        let m = makeManager(seed: ["a", "b"])
        let a = m.notes[0].id, b = m.notes[1].id
        m.setPin(1, forNoteWithID: a)
        m.deleteNote(at: 0)
        check(!m.goToPin(1), "the number is free")
        m.noteUndoManager.undo()
        equal(m.notes.map(\.pin), [1, nil], "undo gives it back")

        m.deleteNote(at: 0)
        m.setPin(1, forNoteWithID: b)
        m.noteUndoManager.undo()
        equal(m.notes.map(\.text), ["a", "b"], "undo after the number went to another note")
        equal(m.notes.map(\.pin), [nil, 1], "leaves it there")

        m.setPin(2, forNoteWithID: a)
        m.deleteNote(at: 0)
        m.restoreTrashed(id: a)
        equal(m.notes.map(\.pin), [2, 1], "a restore gives it back too")
        m.deleteNote(at: 0)
        m.setPin(2, forNoteWithID: b)
        m.restoreTrashed(id: a)
        equal(m.notes.map(\.pin), [nil, 2], "and leaves it when taken")
    }

    suite("the only note, deleted, takes its pin with it") {
        let m = makeManager(seed: ["a"])
        m.setPin(1, forNoteWithID: m.notes[0].id)
        m.deleteNote(at: 0)
        equal(m.notes.map(\.pin), [nil], "the blank left behind has none")
        m.noteUndoManager.undo()
        equal(m.notes.map(\.pin), [1], "undo")
    }

    suite("ties move between notes and are saved") {
        withScratchFolder { base in
            let m = managerOver(base)
            m.currentText = "a"
            m.addNewNote()
            m.currentText = "b"
            let a = m.notes[0].id, b = m.notes[1].id
            let app = FrontApp(bundleID: "com.apple.Safari", name: "Safari", pid: 1)
            let tied = TiedNotes(front: { app }, notes: { m.notes }, apply: m.applyContexts)
            let offer = TieOffer(kind: .app, app: app, context: safari, isTied: false)
            tied.tie(offer, to: a) { _ in }
            equal(m.notes.map(\.context), [safari, nil], "tied")
            tied.tie(offer, to: b) { equal($0, .tied(safari, movedFrom: a), "moved") }
            equal(m.notes.map(\.context), [nil, safari], "to the other note")
            m.applyContexts([ContextChange(noteID: a, context: safari), ContextChange(noteID: UUID(), context: github)])
            equal(m.notes.map(\.context), [safari, nil], "even when the changes do not say to take it off")
            m.flush()
            equal(managerOver(base).notes.map(\.context), [safari, nil], "saved")
            tied.untie(a)
            equal(m.notes.map(\.context), [nil, nil], "untied")
        }
    }

    suite("two notes with one pin, from an index edited elsewhere") {
        withScratchFolder { base in
            let m = managerOver(base)
            m.currentText = "a"
            m.addNewNote()
            m.currentText = "b"
            m.setPin(1, forNoteWithID: m.notes[1].id)
            m.flush()
            let index = base.appendingPathComponent("Notes/.jot/index.json")
            var json = try! JSONSerialization.jsonObject(with: Data(contentsOf: index)) as! [String: Any]
            var items = json["notes"] as! [[String: Any]]
            items[0]["pin"] = 1
            json["notes"] = items
            try! JSONSerialization.data(withJSONObject: json).write(to: index, options: .atomic)

            equal(managerOver(base).notes.map(\.pin), [1, nil], "at launch the first has it")
            m.checkForExternalChanges()
            equal(m.notes.map(\.pin), [nil, 1], "while open, the note that had it does")
            m.flush()
            equal(managerOver(base).notes.map(\.pin), [nil, 1], "and that is what gets saved")
        }
    }
}
