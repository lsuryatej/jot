import Foundation

// Fixes from the 1.7 code review (PR 23): trash ordering and identity,
// retention at launch, password-app copies, and what counts as a bare amount.

func runReviewFixTests() {
    func scratchStore(_ texts: [String]) -> NoteStore {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("jot-review-\(UUID().uuidString)")
            .appendingPathComponent("notes.json")
        let store = NoteStore(fileURL: url, allowsLegacyMigration: false)
        store.save(texts.map { Note(text: $0) })
        return store
    }

    suite("review: the saved retention applies before the launch purge") {
        let store = scratchStore(["keep"])
        let old = TrashedNote(note: Note(text: "deleted long ago"),
                              deletedAt: Date().addingTimeInterval(-40 * 86_400), originalIndex: 0)
        TrashStore(fileURL: store.trashFileURL).save([old])
        let never = NotesManager(store: store, saveDebounce: 0, reminderScheduler: SpyReminderScheduler(),
                                 trashRetention: .never)
        equal(never.trashedNotes.map(\.note.text), ["deleted long ago"], "Never keeps a 40-day-old note")
        let relaunched = NotesManager(store: store, saveDebounce: 0, reminderScheduler: SpyReminderScheduler(),
                                      trashRetention: .never)
        equal(relaunched.trashedNotes.count, 1, "and it's still in trash.json after that launch")
        let thirty = NotesManager(store: store, saveDebounce: 0, reminderScheduler: SpyReminderScheduler())
        check(thirty.trashedNotes.isEmpty, "the 30-day default still purges it")
    }

    suite("review: deleting the only note twice keeps both in Recently Deleted") {
        let m = makeManager(seed: ["first"])
        let firstID = m.notes[0].id
        m.deleteNote(at: 0)
        check(m.notes[0].id != firstID, "the blank left behind has an id of its own")
        m.currentText = "second"
        m.deleteNote(at: 0)
        equal(Set(m.trashedNotes.map(\.note.text)), ["first", "second"], "neither replaced the other")
    }

    suite("review: undoing the only note's deletion refills the blank") {
        let m = makeManager(seed: ["only"])
        let id = m.notes[0].id
        m.deleteNote(at: 0)
        m.noteUndoManager.undo()
        equal(m.notes.map(\.text), ["only"], "no extra blank note beside it")
        equal(m.notes[0].id, id, "the note's own id comes back")
        check(m.trashedNotes.isEmpty, "and it left Recently Deleted")
    }

    suite("review: restoring when a live note has the same id but other text keeps both") {
        let m = makeManager(seed: ["a", "b"])
        let b = m.notes[1]
        m.deleteNote(at: 1)
        // A backup restore can bring the note back with different text.
        var changed = b
        changed.text = "b, edited later"
        m.notes.append(changed)
        check(m.restoreTrashed(id: b.id), "the restore goes through")
        equal(Set(m.notes.map(\.text)), ["a", "b", "b, edited later"], "nothing was lost")
        check(m.trashedNotes.isEmpty, "and Recently Deleted no longer lists it")
    }

    suite("review: a trash write that fails leaves the note in place") {
        let store = scratchStore(["keep", "toss"])
        let blocked = TrashStore(fileURL: URL(fileURLWithPath: "/dev/null/jot/trash.json"))
        let m = NotesManager(store: store, trashStore: blocked, saveDebounce: 0, reminderScheduler: SpyReminderScheduler())
        check(!m.deleteNote(at: 1), "the delete reports failure")
        equal(m.notes.map(\.text), ["keep", "toss"], "the note is still there")
        check(m.trashedNotes.isEmpty, "and not listed as deleted")
    }

    suite("review: a copy made in a password app is written off when it loses focus") {
        let board = FakePasteboard()
        let collector = ClipboardCollector(source: board)
        var got: [String] = []
        collector.onCollect = { got.append($0) }
        collector.start()
        board.frontmost = "com.apple.Passwords"
        board.copy("hunter2")
        collector.appDidDeactivate(bundleID: "com.apple.Passwords")
        board.frontmost = "com.apple.Safari"
        collector.poll()
        equal(got, [], "switching away before the next tick doesn't let it through")
        board.copy("a link")
        collector.poll()
        equal(got, ["a link"], "the next ordinary copy still lands")
        collector.appDidDeactivate(bundleID: "com.apple.Safari")
        board.copy("more")
        collector.poll()
        equal(got, ["a link", "more"], "leaving an ordinary app writes nothing off")
    }

    suite("review: only whole-line amounts count toward a total") {
        func last(_ text: String) -> String? {
            MathExpression.evaluateLines(MathExpression.lines(of: text as NSString)).last??.text
        }
        equal(last("10\n⭐ 5\ntotal"), "10", "a line with other content doesn't count")
        equal(last("10\n5 red\ntotal"), "10", "a three-letter word isn't a currency")
        equal(last("10\n1,200\ntotal"), "1210", "thousands separators still count")
        check(MathExpression.bareQuantity("5 USD") != nil, "a real currency code still counts")
        check(MathExpression.bareQuantity("$5") != nil, "and so does $5")
    }

    // MARK: - 2.0

    func scratchStore(_ base: URL) -> NoteStore {
        NoteStore(fileURL: base.appendingPathComponent("notes.json"), allowsLegacyMigration: false)
    }

    for damage in ["damaged", "unreadable"] {
        suite("review: \(damage == "damaged" ? "a" : "an") \(damage) record of a moved folder never passes for the old folder") {
            withScratchFolder { base in
                let record = base.appendingPathComponent("notes-folder.json")
                let chosen = base.appendingPathComponent("chosen")
                try! FileManager.default.createDirectory(at: chosen, withIntermediateDirectories: true)
                let first = scratchStore(base)
                _ = first.load()
                first.save([Note(text: "old")])
                var notes = try! first.moveNotesFolder(to: chosen, notes: first.load())
                notes[0].text = "new"
                first.save(notes)
                if damage == "damaged" { overwrite(record, "{") } else { chmod(record.path, 0) }

                for launch in ["first", "second"] {
                    let store = scratchStore(base)
                    let shown = store.load()
                    equal(store.problem, .folderForgotten, "\(launch) launch: it says the folder is lost")
                    store.save(shown + [Note(text: "typed at the \(launch) launch")])
                    chmod(record.path, 0o644)
                    if damage == "damaged" { equal(contents(record), "{", "\(launch) launch: saving does not record the old folder") }
                    check(contents(record)?.contains("chosen") == true || damage == "damaged", "\(launch) launch: the record is left alone")
                    if damage == "unreadable" { chmod(record.path, 0) }
                }

                let store = scratchStore(base)
                let used = try? store.useNotesFolder(at: chosen, notes: store.load())
                equal(used?.map(\.text), ["new"], "choosing the folder again brings the notes back")
                equal(scratchStore(base).load().map(\.text), ["new"], "for good")
            }
        }
    }

    suite("review: edits made after a failed move out of notes.json are kept") {
        withScratchFolder { base in
            let old = [Note(text: "one"), Note(text: "two")]
            try! JSONEncoder().encode(old).write(to: base.appendingPathComponent("notes.json"))
            let store = scratchStore(base)
            // Something else puts a file in the new folder at the wrong moment.
            store.willVerify = { overwrite($0.appendingPathComponent("three.md"), "three") }
            var notes = store.load()
            guard case .migrationFailed = store.problem else { return check(false, "the move is refused") }
            notes[0].text = "one, edited"
            store.save(notes)
            equal(scratchStore(base).load().map(\.text), ["one, edited", "two", "three"], "the next launch has the edit, and no doubles")
        }
    }

    suite("review: an index cannot name a file outside the notes folder") {
        for name in ["../escaped.md", "/tmp/escaped.md", "sub/escaped.md", ".hidden.md", "run.command"] {
            withScratchFolder { base in
                let folder = base.appendingPathComponent("Notes"), id = UUID()
                try! FileManager.default.createDirectory(
                    at: folder.appendingPathComponent(".jot"), withIntermediateDirectories: true)
                let index = ["version": 1, "notes": [["id": id.uuidString, "file": name, "hash": ""]]] as [String: Any]
                try! JSONSerialization.data(withJSONObject: index).write(to: folder.appendingPathComponent(".jot/index.json"))
                let library = NoteLibrary(folder: folder, createsFolder: false)
                _ = library.load()
                // As when the note comes back from a backup.
                check(library.save([Note(id: id, text: "back again")]).saved, "\(name): saved")
                equal(NoteLibrary.markdownFiles(in: folder), ["back again.md"], "\(name): under a name of its own")
                equal(try! FileManager.default.contentsOfDirectory(atPath: base.path), ["Notes"], "\(name): nothing beside the folder")
            }
        }
    }
}
