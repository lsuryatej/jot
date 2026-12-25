import Foundation

// The notes folder in use: moving out of 1.7's notes.json, moving folders, text
// that could not be saved, and what NotesManager does about outside changes.

func runNoteStorageTests() {
    let fileManager = FileManager.default

    func store(_ base: URL) -> NoteStore {
        NoteStore(fileURL: base.appendingPathComponent("notes.json"), allowsLegacyMigration: false)
    }
    func manager(_ base: URL, trash: TrashStore? = nil, reminders: ReminderScheduling = SpyReminderScheduler()) -> NotesManager {
        NotesManager(store: store(base), trashStore: trash, saveDebounce: 60, reminderScheduler: reminders)
    }
    func files(_ folder: URL) -> [String] { NoteLibrary.markdownFiles(in: folder).sorted() }
    func notesFolder(_ base: URL) -> URL { base.appendingPathComponent("Notes") }
    /// A directory as 1.7 leaves it.
    func seed17(_ base: URL, _ notes: [Note]) -> Data {
        let data = try! JSONEncoder().encode(notes)
        try! data.write(to: base.appendingPathComponent("notes.json"))
        let images = base.appendingPathComponent("Attachments")
        try! fileManager.createDirectory(at: images, withIntermediateDirectories: true)
        try! Data("png".utf8).write(to: images.appendingPathComponent("a.png"))
        return data
    }
    func removed(_ url: URL) { try! fileManager.removeItem(at: url) }

    // MARK: - Out of notes.json

    suite("migration: every note becomes a file and the old file stays as it was") {
        withScratchFolder { base in
            let notes = [Note(text: "one\n![320](Attachments/a.png)", fontName: "Menlo", cardHeight: 90), Note(text: " "), Note(text: "two")]
            let old = seed17(base, notes)
            let first = store(base)
            equal(first.load(), [notes[0], notes[2]], "same notes, same ids, without the blank one")
            check(first.problem == nil, "nothing to report")
            equal(files(notesFolder(base)), ["one.md", "two.md"], "as files")
            equal(contents(notesFolder(base).appendingPathComponent("Attachments/a.png")), "png", "images are copied")
            equal(contents(base.appendingPathComponent("Attachments/a.png")), "png", "and still where 1.7 looks")

            _ = first.save([Note(id: notes[0].id, text: "changed in 2.0")])
            equal(try? Data(contentsOf: base.appendingPathComponent("notes.json")), old, "notes.json is not written again")
            equal(store(base).load().map(\.text), ["changed in 2.0", "two"], "nor read again")
        }
    }

    suite("migration: a copy that differs is not used") {
        withScratchFolder { base in
            let old = seed17(base, [Note(text: "one"), Note(text: "two")])
            let failing = store(base)
            failing.willVerify = { overwrite($0.appendingPathComponent("two.md"), "tw") }
            equal(failing.load().map(\.text), ["one", "two"], "the notes are still shown")
            guard case .migrationFailed = failing.problem else { return check(false, "it says so") }
            check(failing.problem?.message.contains("two") == true, "it says so, and which")
            check(!fileManager.fileExists(atPath: notesFolder(base).path), "no half-made folder is left")
            equal(try? Data(contentsOf: base.appendingPathComponent("notes.json")), old, "the old file is as it was")
            check(failing.notesFolder == nil, "and still in use")
            check(failing.save([Note(text: "one"), Note(text: "two"), Note(text: "three")]), "saving goes on there")
            equal(store(base).load().map(\.text), ["one", "two", "three"], "and the next launch moves all of it")
            equal(files(notesFolder(base)).count, 3, "into files")
        }
    }

    suite("migration: stopped halfway") {
        withScratchFolder { base in
            let notes = [Note(text: "one"), Note(text: "two")]
            _ = seed17(base, notes)
            let staging = base.appendingPathComponent(".Notes-moving")
            try! fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
            overwrite(staging.appendingPathComponent("one.md"), "one")
            equal(store(base).load(), notes, "before the switch: starts over")
            equal(files(notesFolder(base)), ["one.md", "two.md"], "without doubles")
            check(!fileManager.fileExists(atPath: staging.path), "and clears up")

            removed(base.appendingPathComponent("notes-folder.json"))
            equal(store(base).load(), notes, "after the switch but before it was recorded: nothing doubled")
            _ = store(base).save([Note(text: "three")])
            removed(base.appendingPathComponent("notes-folder.json"))
            overwrite(base.appendingPathComponent("notes.json"),
                      String(decoding: try! JSONEncoder().encode(notes + [Note(text: "only in the old file")]), as: UTF8.self))
            equal(Set(store(base).load().map(\.text)), ["one", "two", "three", "only in the old file"], "whatever is in only one of them is kept")
        }
    }

    suite("notes written in an older Jot after the move are added") {
        func old(_ base: URL) -> URL { base.appendingPathComponent("notes.json") }
        func write17(_ base: URL, _ notes: [Note]) { try! JSONEncoder().encode(notes).write(to: old(base)) }

        withScratchFolder { base in
            let one = Note(text: "one"), two = Note(text: "two"), gone = Note(text: "deleted in 2.0")
            _ = seed17(base, [one, two, gone])
            _ = store(base).load()
            _ = store(base).persist([one, Note(id: two.id, text: "two, changed in 2.0")], deleting: [gone.id])

            try! Data("new".utf8).write(to: base.appendingPathComponent("Attachments/new.png"))
            let written = Note(text: "written there\n![320](Attachments/new.png)", fontName: "Menlo")
            write17(base, [Note(id: one.id, text: "one, changed there"), Note(id: two.id, text: "two, changed there"), gone, Note(text: " "), written])
            let before = try? Data(contentsOf: old(base))

            check(!store(base).load(backingUp: false).contains { $0.text.contains("there") }, "the command-line tool leaves them to the app, which can say so")
            let next = store(base)
            let loaded = next.load()
            equal(loaded.map(\.text),
                  ["one", "two, changed in 2.0", "one, changed there", "two, changed there", written.text],
                  "new and changed notes come last, and nothing that was here changes or comes back")
            equal(loaded.last, written, "a new note keeps its id and font")
            equal(Set(loaded.map(\.id)).count, 5, "every note has an id of its own")
            equal(next.problem, .addedFromOldFile(3), "and it says so")
            equal(contents(notesFolder(base).appendingPathComponent("Attachments/new.png")), "new", "with its image")
            equal(try? Data(contentsOf: old(base)), before, "the old file is only read")

            let again = store(base)
            equal(again.load(), loaded, "once")
            check(again.problem == nil, "and says nothing the second time")
            _ = again.persist(Array(loaded.prefix(2)), deleting: Set(loaded.dropFirst(2).map(\.id)))
            equal(store(base).load().count, 2, "deleting them is final")

            let away = base.appendingPathComponent("away.json")
            try! fileManager.moveItem(at: old(base), to: away)
            equal(store(base).load().count, 2, "without the old file")
            try! fileManager.moveItem(at: away, to: old(base))
            equal(store(base).load().count, 2, "or with it back, nothing is added")
            overwrite(old(base), "not notes")
            equal(store(base).load().count, 2, "nor from a file that cannot be read")
            equal(contents(old(base)), "not notes", "which stays where it is")
        }
        withScratchFolder { base in
            _ = store(base).load()
            _ = store(base).save([Note(text: "started with 2.0")])
            write17(base, [Note(text: "first note in an older Jot")])
            equal(store(base).load().map(\.text), ["started with 2.0", "first note in an older Jot"], "with no old file at the start")
        }
        withScratchFolder { base in
            _ = seed17(base, [Note(text: "one")])
            let chosen = base.appendingPathComponent("chosen"), unplugged = base.appendingPathComponent("unplugged")
            try! fileManager.createDirectory(at: chosen, withIntermediateDirectories: true)
            let used = store(base)
            _ = try! used.moveNotesFolder(to: chosen, notes: used.load())
            write17(base, [Note(text: "one"), Note(text: "two")])
            try! fileManager.moveItem(at: chosen, to: unplugged)
            check(!store(base).load().contains { $0.text == "two" }, "a folder that is missing gets nothing")
            try! fileManager.moveItem(at: unplugged, to: chosen)
            equal(store(base).load().map(\.text), ["one", "two"], "until it is back")
            equal(files(chosen), ["one.md", "two.md"], "in the folder the user chose")
        }
        withScratchFolder { base in
            _ = seed17(base, [Note(text: "one")])
            _ = store(base).load()
            overwrite(base.appendingPathComponent("notes-folder.json"), "{\"version\":1,\"notesFile\":\"\(old(base).path)\"}")
            write17(base, [Note(text: "one"), Note(text: "maybe old, maybe new")])
            equal(store(base).load().count, 1, "a record without the moved texts cannot tell, so nothing is added")
            write17(base, [Note(text: "one"), Note(text: "maybe old, maybe new"), Note(text: "new")])
            equal(store(base).load().map(\.text), ["one", "new"], "and from then on it can")
        }
    }

    suite("migration: into a folder that already has files") {
        withScratchFolder { base in
            _ = seed17(base, [Note(text: "one")])
            try! fileManager.createDirectory(at: notesFolder(base), withIntermediateDirectories: true)
            overwrite(notesFolder(base).appendingPathComponent("one.md"), "somebody else's")
            equal(store(base).load().map(\.text), ["one", "somebody else's"], "both")
            equal(contents(notesFolder(base).appendingPathComponent("one.md")), "somebody else's", "and the file there is not replaced")
        }
    }

    suite("a copied Jot directory does not lead a test run to the real folder") {
        withScratchFolder { base in
            let real = base.appendingPathComponent("real"), scratch = base.appendingPathComponent("scratch")
            let chosen = base.appendingPathComponent("chosen")
            for folder in [real, chosen] { try! fileManager.createDirectory(at: folder, withIntermediateDirectories: true) }
            let used = store(real)
            _ = used.load()
            _ = try! used.moveNotesFolder(to: chosen, notes: [Note(text: "real note")])
            try! fileManager.copyItem(at: real, to: scratch)
            let before = getenv("JOT_NOTES_FILE").map { String(cString: $0) }
            setenv("JOT_NOTES_FILE", scratch.appendingPathComponent("notes.json").path, 1)
            let run = NoteStore(allowsLegacyMigration: false)
            _ = run.load()
            _ = run.save([Note(text: "scribble")])
            equal(run.notesFolder?.path, notesFolder(scratch).path, "it uses the folder beside the override")
            equal(files(chosen), ["real note.md"], "and the chosen one is untouched")
            equal(Attachments.directoryURL().path, notesFolder(scratch).path + "/Attachments", "images go to the folder in use")
            if let before { setenv("JOT_NOTES_FILE", before, 1) } else { unsetenv("JOT_NOTES_FILE") }
            equal(store(real).load().map(\.text), ["real note"], "the real one still finds its folder")
        }
    }

    // MARK: - A folder that comes and goes

    suite("a chosen folder that is missing at launch") {
        withScratchFolder { base in
            let disk = base.appendingPathComponent("Disk"), away = base.appendingPathComponent("away")
            let chosen = disk.appendingPathComponent("Notes")
            try! fileManager.createDirectory(at: chosen, withIntermediateDirectories: true)
            var first: NoteStore? = store(base)
            _ = first!.load()
            let notes = try! first!.moveNotesFolder(to: chosen, notes: [Note(text: "one"), Note(text: "two")])
            _ = first!.load()
            // Edited while the disk is gone, then quit.
            try! fileManager.moveItem(at: disk, to: away)
            _ = first!.persist([Note(id: notes[0].id, text: "one, edited"), notes[1]])
            first = nil

            let m = manager(base)
            equal(m.notes.map(\.text), [""], "opens blank")
            equal(m.storageProblem, .folderUnavailable(chosen.path), "and says why")
            check(!fileManager.fileExists(atPath: disk.path), "without making the folder")
            m.currentText = "typed meanwhile"
            check(!m.flush(), "a save reports that it failed")
            check(m.availableBackups().first.map(m.restoreBackup) == false, "no restoring over a folder that cannot be seen")

            try! fileManager.moveItem(at: away, to: disk)
            check(m.checkForExternalChanges(), "the disk is back")
            equal(m.notes.map(\.text), ["one, edited", "two", "typed meanwhile"], "with both edits in")
            equal(m.currentText, "typed meanwhile", "and the note on screen still there")
            check(m.storageProblem == nil, "the message goes away")
            equal(files(chosen).count, 3, "all on disk")
            check(!fileManager.fileExists(atPath: base.appendingPathComponent("unsaved-notes.json").path), "nothing left waiting")
        }
    }

    suite("text that could not be saved meets a file that has moved on") {
        withScratchFolder { base in
            let first = store(base)
            let note = Note(text: "plan")
            _ = first.save([note])
            let url = notesFolder(base).appendingPathComponent("plan.md")
            let waiting = [NoteLibrary.UnsavedNote(note: Note(id: note.id, text: "plan, mine"), baseHash: "of an older text")]
            try! JSONEncoder().encode(waiting).write(to: base.appendingPathComponent("unsaved-notes.json"))
            overwrite(url, "plan, theirs")
            equal(store(base).load().map(\.text), ["plan, theirs", "plan, mine"], "both are kept")
            equal(contents(url), "plan, theirs", "the file as it was")
        }
    }

    suite("Jot's own folder, removed between launches") {
        withScratchFolder { base in
            let notes = [Note(text: "one", fontName: "Menlo"), Note(text: "two")]
            _ = store(base).save(notes)
            _ = store(base).load()
            removed(notesFolder(base))
            let next = store(base)
            equal(next.load(), notes, "is made again from the last backup")
            equal(next.problem, .folderRebuilt, "and says so")
            equal(files(notesFolder(base)), ["one.md", "two.md"], "on disk too")
        }
        withScratchFolder { base in
            let notes = [Note(text: "zebra", fontName: "Menlo"), Note(text: "apple")]
            _ = store(base).save(notes)
            _ = store(base).load()
            overwrite(notesFolder(base).appendingPathComponent(".jot/index.json"), "nonsense")
            equal(store(base).load(), notes, "a damaged index is made up for by the backup")
        }
    }

    // MARK: - Choosing a folder

    suite("moving the notes folder copies, checks and switches") {
        withScratchFolder { base in
            let old = notesFolder(base), chosen = base.appendingPathComponent("Vault")
            try! fileManager.createDirectory(at: chosen, withIntermediateDirectories: true)
            overwrite(chosen.appendingPathComponent("one.md"), "from the vault")
            _ = seed17(base, [Note(text: "one", pin: 1), Note(text: "two")])
            let m = manager(base)
            m.setText("two, edited", at: 1)
            try! m.moveNotesFolder(to: chosen)
            equal(m.notes.map(\.text), ["one", "two, edited", "from the vault"], "notes already there join in")
            equal(m.currentText, "two, edited", "the note on screen stays")
            equal(files(chosen), ["one 2.md", "one.md", "two.md"], "nothing there is replaced, and names are kept")
            equal(contents(chosen.appendingPathComponent("Attachments/a.png")), "png", "images come along")
            equal(files(old), ["one.md", "two.md"], "the old folder is left")
            m.setText("two, again", at: 1)
            m.flush()
            equal(contents(old.appendingPathComponent("two.md")), "two, edited", "and no longer written to")
            equal(manager(base).notes, m.notes, "a relaunch finds the new one")

            try! m.moveNotesFolder(to: old)
            equal(m.notes.prefix(3).map(\.text), ["one", "two, again", "from the vault"], "moving back brings the newer text")
            check(m.notes.contains { $0.text == "two, edited" }, "and keeps what the old folder had as a copy")
            equal(m.notes.filter { $0.pin == 1 }.count, 1, "one note has the pin")
        }
    }

    suite("moving the notes folder refuses rather than guesses") {
        withScratchFolder { base in
            _ = seed17(base, [Note(text: "one")])
            let m = manager(base)
            func fails(_ expected: NoteStore.MoveError, _ folder: URL, _ label: String) {
                do { try m.moveNotesFolder(to: folder); check(false, label) } catch { equal(error as? NoteStore.MoveError, expected, label) }
            }
            fails(.sameFolder, notesFolder(base), "the folder it is in")
            fails(.insideNotesFolder, notesFolder(base).appendingPathComponent("Attachments"), "a folder inside it")
            fails(.notAFolder, base.appendingPathComponent("nowhere"), "one that is not there")
            let clash = base.appendingPathComponent("Clash")
            try! fileManager.createDirectory(at: clash.appendingPathComponent("Attachments"), withIntermediateDirectories: true)
            overwrite(clash.appendingPathComponent("Attachments/a.png"), "another picture")
            fails(.imageClash("a.png"), clash, "one with a different image of that name")
            equal(files(clash), [], "which is left as it was found")
            equal(m.notesFolder?.path, notesFolder(base).path, "and the notes stay where they were")
            check(m.flush(), "and can be saved")
        }
    }

    suite("using a folder where it is") {
        withScratchFolder { base in
            let a = base.appendingPathComponent("A"), b = base.appendingPathComponent("B")
            try! fileManager.createDirectory(at: a, withIntermediateDirectories: true)
            let m = manager(base)
            m.currentText = "one"
            try! m.moveNotesFolder(to: a)
            try! fileManager.moveItem(at: a, to: b)
            m.currentText = "one, edited"
            check(!m.flush(), "renamed in Finder: saving fails")
            try! m.useNotesFolder(at: b)
            equal(m.notes.map(\.text), ["one, edited"], "pointed at it, Jot carries on with the text it kept")
            equal(files(b), ["one.md"], "in the same file")
            equal(manager(base).notesFolder?.path, b.path, "from then on")
        }
        withScratchFolder { base in
            let empty = base.appendingPathComponent("Empty")
            try! fileManager.createDirectory(at: empty, withIntermediateDirectories: true)
            _ = store(base).save([Note(text: "one")])
            let m = manager(base)
            try! m.useNotesFolder(at: empty)
            equal(m.notes.map(\.text), [""], "an empty folder can be chosen on purpose")
            let next = store(base)
            equal(next.load().map(\.text), [""], "and is believed at the next launch")
            check(next.problem == nil, "without a warning")
        }
    }

    // MARK: - Deleting, restoring, backups

    suite("a file goes only after Recently Deleted has the text") {
        withScratchFolder { base in
            _ = store(base).save([Note(text: "keep"), Note(text: "toss", pin: 2)])
            let blocked = manager(base, trash: TrashStore(fileURL: URL(fileURLWithPath: "/dev/null/jot/trash.json")))
            check(!blocked.deleteNote(at: 1), "the trash cannot be written")
            equal(files(notesFolder(base)), ["keep.md", "toss.md"], "so the file stays")

            let m = manager(base)
            let toss = m.notes[1]
            check(m.deleteNote(at: 1), "deleted")
            equal(files(notesFolder(base)), ["keep.md"], "the file is gone")
            equal(TrashStore(fileURL: base.appendingPathComponent("trash.json")).load().map(\.note), [toss], "the text is not")
            m.notes[0].pin = 2
            check(m.restoreTrashed(id: toss.id), "restored")
            equal(files(notesFolder(base)), ["keep.md", "toss.md"], "the file is back under its name")
            equal(m.notes.map(\.pin), [2, nil], "without taking back a pin given away since")

            m.deleteNote(at: 0)
            m.noteUndoManager.undo()
            equal(files(notesFolder(base)), ["keep.md", "toss.md"], "undo puts a file back too")
            m.noteUndoManager.redo()
            equal(files(notesFolder(base)), ["toss.md"], "and redo removes it")
            equal(manager(base).notes.map(\.text), ["toss"], "none of which comes back at launch")
        }
    }

    suite("clearing a note and moving on removes its file; losing the list does not") {
        withScratchFolder { base in
            _ = store(base).save([Note(text: "one"), Note(text: "two")])
            let m = manager(base)
            m.currentText = ""
            m.previousNote()
            equal(files(notesFolder(base)), ["one.md"], "even before the cleared text was saved")
            m.notes = [Note()]
            m.currentIndex = 0
            m.flush()
            equal(files(notesFolder(base)), ["one.md"], "a list emptied by a bug removes nothing")
            m.checkForExternalChanges()
            equal(m.notes.last?.text, "one", "and the note returns")
        }
    }

    suite("a backup from 1.7 restores into the folder") {
        withScratchFolder { base in
            let kept = Note(text: "one")
            _ = store(base).save([kept, Note(text: "new since")])
            let backups = base.appendingPathComponent("Backups")
            try! fileManager.createDirectory(at: backups, withIntermediateDirectories: true)
            overwrite(backups.appendingPathComponent("notes-20260101-120000.json"),
                      "[{\"id\":\"\(kept.id.uuidString)\",\"text\":\"one, long ago\"},{\"id\":\"\(UUID().uuidString)\",\"text\":\"gone since\"}]")
            let m = manager(base)
            let old = m.availableBackups().first { $0.url.lastPathComponent.contains("20260101") }!
            check(m.restoreBackup(old), "restored")
            equal(m.notes.map(\.text), ["one, long ago", "gone since"], "its notes are shown")
            equal(files(notesFolder(base)), ["gone since.md", "one.md"], "and are the files, the replaced ones gone")
            check(m.restoreBackup(m.availableBackups().first(where: \.isPreRestore)!), "the copy made first restores too")
            equal(manager(base).notes.map(\.text), ["one", "new since"], "and undoes it, on disk")
        }
    }

    suite("a note removed elsewhere is in a backup") {
        withScratchFolder { base in
            let s = store(base)
            _ = s.load()
            let notes = [Note(text: "one"), Note(text: "written this session")]
            _ = s.save(notes)
            removed(notesFolder(base).appendingPathComponent("written this session.md"))
            _ = s.check(notes)
            usleep(1_600_000)
            equal(s.check(notes).notes?.map(\.text), ["one"], "it leaves the list")
            let backup = try? JSONDecoder().decode([Note].self, from: Data(contentsOf: s.backupFileURL))
            equal(backup, notes, "and the backup has it, though it was written after launch")
        }
    }

    suite("a note removed while Jot was not running is in a backup") {
        withScratchFolder { base in
            _ = store(base).save([Note(text: "one")])
            let m = manager(base)
            m.addNewNote()
            m.currentText = "written last session"
            m.flushForTermination()
            removed(notesFolder(base).appendingPathComponent("written last session.md"))
            usleep(1_100_000)
            let next = manager(base)
            equal(next.notes.map(\.text), ["one"], "it is not listed")
            let found = next.availableBackups().contains { backup in
                contents(backup.url)?.contains("written last session") == true
            }
            check(found, "but one of the backups in the menu has it")
        }
    }

    suite("the index arrives before the files") {
        withScratchFolder { base in
            let notes = [Note(text: "one", fontName: "Menlo"), Note(text: "two", pin: 2)]
            _ = store(base).save(notes)
            let folder = notesFolder(base), away = base.appendingPathComponent("two.md")
            try! fileManager.moveItem(at: folder.appendingPathComponent("two.md"), to: away)
            let late = NoteStore(fileURL: base.appendingPathComponent("notes.json"), allowsLegacyMigration: false)
            let first = late.load()
            equal(first, [notes[0]], "what is there is shown")
            try! fileManager.moveItem(at: away, to: folder.appendingPathComponent("two.md"))
            equal(late.check(first).notes, notes, "and the rest is the same note when it comes")
        }
    }

    // MARK: - The open note

    suite("outside changes reach the list without moving the reader") {
        withScratchFolder { base in
            _ = store(base).save([Note(text: "one"), Note(text: "two\n5m timer"), Note(text: "three\nremind 23:59")])
            let spy = SpyReminderScheduler()
            let m = manager(base, reminders: spy)
            m.currentIndex = 1
            let id = m.currentNoteID
            var synced: [Note]?
            m.onPersist = { synced = $0 }
            let folder = notesFolder(base)
            overwrite(folder.appendingPathComponent("one.md"), "one\n10m timer")
            overwrite(folder.appendingPathComponent("two.md"), "two, elsewhere\n7m timer")
            m.checkForExternalChanges()
            equal(m.currentNoteID, id, "the same note is on screen")
            equal(m.currentText, "two, elsewhere\n7m timer", "with its new text")
            equal(synced, m.notes, "and syncing hears of it")
            check(m.activeTimerEnd == nil, "a countdown that arrives in a file does not start")
            m.currentText += "\nmore"
            check(m.activeTimerEnd == nil, "nor on the next keystroke")
        }
    }

    suite("a conflict leaves what is being typed on screen") {
        withScratchFolder { base in
            _ = store(base).save([Note(text: "plan", pin: 1), Note(text: "other")])
            let m = manager(base)
            m.currentIndex = 0
            let id = m.notes[0].id
            m.currentText = "plan, typed here"
            overwrite(notesFolder(base).appendingPathComponent("plan.md"), "plan, typed there")
            m.checkForExternalChanges()
            equal(m.notes.map(\.text), ["plan, typed there", "plan, typed here", "other"], "both versions")
            equal(m.currentText, "plan, typed here", "the reader stays with their own")
            equal(m.notes[0].id, id, "the original keeps its id")
            equal(m.storageProblem, .conflict(1), "and it is said")
            m.viewStates[id] = NoteViewState(selection: NSRange(location: 4, length: 0), scrollOrigin: .zero)
            equal(m.viewStates[m.currentNoteID!]?.selection.location, 4, "the caret carries over")
            m.storageProblem = nil
            m.currentText += "!"
            m.flush()
            check(m.storageProblem == nil, "a closed message stays closed")
            equal(files(notesFolder(base)).count, 3, "and there is one copy, not one per save")
        }
    }

    suite("the folder watcher sees other programs and not Jot") {
        withScratchFolder { base in
            _ = store(base).save([Note(text: "one")])
            let m = manager(base)
            m.watchNotesFolder()
            func wait(_ seconds: Double, until done: () -> Bool) {
                let end = Date(timeIntervalSinceNow: seconds)
                while !done(), Date() < end { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05)) }
            }
            wait(0.5) { false }
            let other = Process()
            other.executableURL = URL(fileURLWithPath: "/bin/sh")
            other.arguments = ["-c", "printf 'from a shell' > \"$1\"", "sh", notesFolder(base).appendingPathComponent("shell.md").path]
            try! other.run()
            other.waitUntilExit()
            wait(5) { m.notes.count == 2 }
            equal(m.notes.map(\.text), ["one", "from a shell"], "a file written by another program appears by itself")
        }
    }

    suite("a new note names its file once it is left") {
        withScratchFolder { base in
            let m = manager(base)
            m.currentText = "Shop"
            m.flush()
            m.currentText = "Shopping list\nmilk"
            m.addNewNote()
            m.currentText = "Next"
            m.previousNote()
            m.currentText = "Renamed\nmilk"
            m.flush()
            equal(files(notesFolder(base)), ["Next.md", "Shopping list.md"], "the title it had when left")
            equal(m.renameFileToMatchTitle(noteID: m.notes[0].id), "Renamed.md", "until renamed on request")
            equal(m.fileURL(ofNoteWithID: m.notes[0].id)?.lastPathComponent, "Renamed.md", "which is where it is found")
        }
    }

    suite("a Screen Edge card that is not the current note is still being written") {
        withScratchFolder { base in
            let m = manager(base)
            m.currentText = "first"
            m.appendNote()
            m.appendNote()
            m.setText("Gro", at: 1)
            m.flush()
            m.setText("Groceries", at: 1)
            m.flush()
            equal(files(notesFolder(base)), ["Groceries.md", "first.md"], "its file follows the title between saves")
        }
    }

    suite("a copy does not take a pin, tie or date") {
        let tie = NoteContext(kind: .app, value: "com.apple.Safari", label: "Safari")
        let live = Note(text: "live", pin: 1, context: tie, daily: "2026-12-24")
        let copy = live.duplicate()
        check(copy.id != live.id && copy.pin == 1 && copy.context == tie && copy.daily == "2026-12-24", "a rebuilt note has every field")
        let yielded = copy.yielding(to: [live])
        check(yielded.pin == nil && yielded.context == nil && yielded.daily == nil, "and gives up what another note is using")
        equal(live.yielding(to: [live]), live, "but not to itself")
    }
}
