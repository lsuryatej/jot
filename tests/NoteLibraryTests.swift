import Foundation

// The notes folder on its own: one Markdown file per note plus an index. What
// matters most here is what it refuses to do, which is lose text.

/// A folder in the temporary directory, removed when the closure returns.
func withScratchFolder(_ body: (URL) -> Void) {
    let folder = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath()
        .appendingPathComponent("jot-library-\(UUID().uuidString)", isDirectory: true)
    try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    body(folder)
    chmod(folder.path, 0o755)
    try? FileManager.default.removeItem(at: folder)
}

func contents(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }

/// Written the way another program would: whole, and with a new date.
func overwrite(_ url: URL, _ text: String) {
    try! Data(text.utf8).write(to: url, options: .atomic)
}

func runNoteLibraryTests() {
    let long = Date(timeIntervalSinceNow: 60)

    func library(_ folder: URL, creates: Bool = false) -> NoteLibrary {
        NoteLibrary(folder: folder, createsFolder: creates)
    }
    func files(_ folder: URL) -> [String] { NoteLibrary.markdownFiles(in: folder).sorted() }
    func inode(_ url: URL) -> UInt64 { var s = stat(); stat(url.path, &s); return s.st_ino }
    func index(_ folder: URL) -> URL { folder.appendingPathComponent(".jot/index.json") }
    func file(_ folder: URL, _ name: String) -> URL { folder.appendingPathComponent(name) }

    suite("library: a note is a file, and comes back with everything it had") {
        withScratchFolder { folder in
            let notes = [
                Note(text: "# Groceries\nmilk", fontName: "Menlo", fontSize: 15, cardHeight: 120, pin: 3,
                     context: NoteContext(kind: .website, value: "github.com", label: "GitHub"), daily: "2026-12-24"),
                Note(text: "Rent maths\n1200 / 2"),
                Note(text: "  \n"),
            ]
            check(library(folder).save(notes).saved, "saved")
            equal(files(folder), ["Groceries.md", "Rent maths.md"], "named after their titles, the blank one not written")
            equal(contents(file(folder, "Groceries.md")), "# Groceries\nmilk", "nothing but the text in the file")
            let loaded = library(folder).load()
            equal(loaded.notes, Array(notes.prefix(2)), "id, order, font, height, pin, tie and date all return")
            equal((try? FileManager.default.contentsOfDirectory(atPath: folder.path + "/.jot")), ["index.json"],
                  "and no temporary files are left")
        }
    }

    suite("library: only the file that changed is written") {
        withScratchFolder { folder in
            let lib = library(folder)
            var notes = [Note(text: "one"), Note(text: "two")]
            _ = lib.save(notes)
            let one = inode(file(folder, "one.md")), two = inode(file(folder, "two.md")), before = inode(index(folder))
            _ = lib.save(notes)
            equal(inode(index(folder)), before, "saving the same thing again writes nothing at all")
            notes[1].text = "two and more"
            _ = lib.save(notes)
            equal(inode(file(folder, "one.md")), one, "the other note's file is not touched")
            check(inode(file(folder, "two.md")) != two, "the changed one is replaced")
            notes.swapAt(0, 1)
            let changed = inode(file(folder, "two.md"))
            _ = lib.save(notes)
            equal(inode(file(folder, "two.md")), changed, "reordering writes no note")
            equal(library(folder).load().notes?.map(\.text), ["two and more", "one"], "only the index")
        }
    }

    suite("library: the name follows the title until the note is left") {
        withScratchFolder { folder in
            let lib = library(folder)
            var note = Note(text: "Gro")
            _ = lib.save([note], editing: [note.id])
            equal(files(folder), ["Gro.md"], "first save")
            note.text = "groceries"
            _ = lib.save([note], editing: [note.id])
            note.text = "Groceries\nmilk"
            _ = lib.save([note], editing: [note.id])
            equal(files(folder), ["Groceries.md"], "still being written, so it is renamed, even only in case")
            note.text = "Shopping\nmilk"
            _ = lib.save([note], editing: [])
            equal(files(folder), ["Shopping.md"], "the save that comes with leaving still counts")
            note.text = "Food\nmilk"
            _ = lib.save([note], editing: [note.id])
            equal(files(folder), ["Shopping.md"], "and after that the name stays")
            equal(contents(file(folder, "Shopping.md")), "Food\nmilk", "with the new text in it")

            equal(lib.renameToMatchTitle(note, in: [note]), "Food.md", "until asked to match")
            equal(files(folder), ["Food.md"], "one file, renamed")
            equal(library(folder).load().notes, [note], "and the index knows")

            let again = library(folder)
            _ = again.load()
            note.text = "Fruit"
            _ = again.save([note], editing: [note.id])
            equal(files(folder), ["Food.md"], "after a relaunch a name is fixed from the start")
        }
    }

    suite("library: names that clash or that a disk refuses") {
        withScratchFolder { folder in
            overwrite(file(folder, "todo.md"), "already here")
            let lib = library(folder)
            let titles = ["Todo", "TODO", "a/b:c", ".hidden", "CON", String(repeating: "👨‍👩‍👧‍👦", count: 80), "\u{7}\t", "é", "e\u{301}"]
            let notes = titles.map { Note(text: $0 + "\nbody") }
            check(lib.save(notes).saved, "all saved")
            let names = notes.map { lib.fileNames[$0.id] ?? "" }
            equal(Array(names.prefix(5)), ["Todo 2.md", "TODO 3.md", "a-b-c.md", "hidden.md", "CON note.md"], "numbered or made safe")
            check(names[5].utf8.count <= 255, "a long name in emoji fits")
            equal(names[8], "é 2.md", "two spellings of one accent are one name")
            equal(contents(file(folder, "todo.md")), "already here", "a file that was there is never written over")
            equal(Set(names.map { $0.lowercased() }).count, notes.count, "every note has its own")
        }
    }

    suite("library: a cleared note has no file, and gets the same one back") {
        withScratchFolder { folder in
            let lib = library(folder)
            var note = Note(text: "Plan")
            _ = lib.save([note])
            note.text = ""
            _ = lib.save([note])
            equal(files(folder), [], "blank notes are not written")
            note.text = "Other"
            _ = lib.save([note], editing: [note.id])
            equal(files(folder), ["Plan.md"], "text typed next goes back under the old name")
        }
    }

    suite("library: changes made elsewhere") {
        withScratchFolder { folder in
            let lib = library(folder)
            let notes = [Note(text: "one", pin: 1), Note(text: "two"), Note(text: "three")]
            _ = lib.save(notes)
            check(lib.check(notes).notes == nil, "nothing changed, nothing reported")

            overwrite(file(folder, "two.md"), "two, edited")
            var outcome = lib.check(notes)
            equal(outcome.notes?.map(\.text), ["one", "two, edited", "three"], "an edited file is reloaded")
            equal(outcome.updated, [notes[1].id], "and named as the one that changed")

            try? FileManager.default.moveItem(at: file(folder, "one.md"), to: file(folder, "uno.md"))
            overwrite(file(folder, "new.md"), "a new one")
            overwrite(file(folder, "empty.md"), "")
            outcome = lib.check(outcome.notes!)
            equal(outcome.notes?.map(\.text), ["one", "two, edited", "three", "a new one"], "a new file goes at the end, an empty one is ignored")
            equal(outcome.notes?.first, notes[0], "a renamed file is still the same note, pin and all")
            equal(lib.fileNames[notes[0].id], "uno.md", "under its new name")
            equal(library(folder).load().notes, outcome.notes, "and all of it is in the index straight away")
        }
    }

    suite("library: a missing file is waited for before the note goes") {
        withScratchFolder { folder in
            let lib = library(folder)
            let notes = [Note(text: "one", fontName: "Menlo"), Note(text: "two")]
            _ = lib.save(notes)
            try? FileManager.default.removeItem(at: file(folder, "one.md"))
            let first = lib.check(notes)
            check(first.notes == nil && first.needsRecheck, "not dropped at first sight")
            let second = lib.check(notes, now: long)
            equal(second.notes?.map(\.text), ["two"], "but dropped when it stays away")
            equal(second.removed, [notes[0]], "and reported")
            overwrite(file(folder, "one.md"), "one")
            equal(lib.check(second.notes!).notes, notes, "back again, it is the same note in the same place")
        }
        withScratchFolder { folder in
            let lib = library(folder)
            var notes = [Note(text: "one")]
            _ = lib.save(notes)
            try? FileManager.default.removeItem(at: file(folder, "one.md"))
            notes[0].text = "one, still typing"
            equal(lib.check(notes, now: long).notes?.count, nil, "a note being edited is kept")
            check(lib.save(notes).saved, "and the next save")
            equal(contents(file(folder, "one.md")), "one, still typing", "puts the file back")
        }
    }

    suite("library: changed on both sides keeps both") {
        withScratchFolder { folder in
            let lib = library(folder)
            var notes = [Note(text: "Plan\na", fontSize: 14, pin: 2), Note(text: "last")]
            _ = lib.save(notes)
            overwrite(file(folder, "Plan.md"), "Plan\nfrom elsewhere")
            notes[0].text = "Plan\nfrom Jot"
            let at = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 24, hour: 9, minute: 38))!
            let outcome = lib.save(notes, now: at)
            check(outcome.saved, "saved")
            equal(outcome.notes?.map(\.text), ["Plan\nfrom elsewhere", "Plan\nfrom Jot", "last"], "both, side by side")
            equal(contents(file(folder, "Plan.md")), "Plan\nfrom elsewhere", "the file on disk is not written over")
            equal(contents(file(folder, "Plan (conflict 2026-12-24 0938).md")), "Plan\nfrom Jot", "Jot's is in a file of its own")
            equal(outcome.notes?[0].id, notes[0].id, "the version on disk keeps the note")
            equal(outcome.conflicts[notes[0].id], outcome.notes?[1].id, "and the copy is named")
            check(outcome.notes?[1].pin == nil && outcome.notes?[1].fontSize == 14, "the copy has the font but not the pin")
            equal(lib.save(outcome.notes!).notes, nil, "once")
        }
        withScratchFolder { folder in
            let lib = library(folder)
            var notes = [Note(text: "same")]
            _ = lib.save(notes)
            overwrite(file(folder, "same.md"), "same edit")
            notes[0].text = "same edit"
            _ = lib.save(notes)
            equal(files(folder), ["same.md"], "the same edit on both sides is no conflict")
        }
    }

    suite("library: a file it cannot read is left alone") {
        withScratchFolder { folder in
            let bytes = Data([0x68, 0x69, 0xFF, 0xFE, 0x00])
            try! bytes.write(to: file(folder, "latin.md"))
            let lib = library(folder)
            let loaded = lib.load()
            equal(loaded.notes, [], "it is not a note")
            equal(loaded.unreadable, ["latin.md"], "and is reported")
            _ = lib.save([Note(text: "latin")])
            equal(try? Data(contentsOf: file(folder, "latin.md")), bytes, "a note with that title does not replace it")
        }
        withScratchFolder { folder in
            let lib = library(folder)
            var notes = [Note(text: "a"), Note(text: "b", fontName: "Menlo"), Note(text: "c")]
            _ = lib.save(notes)
            let bytes = Data([0xFF, 0xFE, 0x61])
            try! bytes.write(to: file(folder, "b.md"), options: .atomic)
            check(lib.check(notes).notes == nil, "damaged while open: the note stays as it was")
            notes[1].text = "b, edited"
            let outcome = lib.save(notes)
            equal(outcome.unsaved.map(\.note.text), ["b, edited"], "an edit is reported as not saved")
            equal(try? Data(contentsOf: file(folder, "b.md")), bytes, "and the bytes are not written over")

            let next = library(folder)
            let loaded = next.load()
            equal(loaded.notes?.map(\.text), ["a", "c"], "after a relaunch the rest is there")
            _ = next.save(loaded.notes! + [Note(text: "d")])
            overwrite(file(folder, "b.md"), "b")
            let back = next.check(library(folder).load().notes!.filter { $0.text != "b" })
            equal(back.notes?.first { $0.text == "b" }, Note(id: notes[1].id, text: "b", fontName: "Menlo"), "readable again, it has its font")
            equal(back.notes?.map(\.text), ["a", "b", "c", "d"], "and its place")
        }
        withScratchFolder { folder in
            let text = "\u{FEFF}windows\r\nlines"
            overwrite(file(folder, "w.md"), text)
            let lib = library(folder)
            var notes = lib.load().notes!
            notes[0].text += "\r\nmore"
            _ = lib.save(notes)
            equal(try? Data(contentsOf: file(folder, "w.md")), Data((text + "\r\nmore").utf8), "a byte order mark and Windows line endings survive")
        }
    }

    suite("library: losing the index loses no text") {
        withScratchFolder { folder in
            let notes = [Note(text: "zebra", fontName: "Menlo", pin: 1), Note(text: "apple"), Note(text: "mango")]
            _ = library(folder).save(notes)
            try? FileManager.default.removeItem(at: index(folder))
            equal(Set(library(folder).load().notes!.map(\.text)), ["zebra", "apple", "mango"], "missing: every file is still a note")
            equal(library(folder).load(remembering: notes).notes, notes, "and a backup gives back order, ids and fonts")

            overwrite(index(folder), "{ half an ind")
            equal(library(folder).load(remembering: notes).notes, notes, "damaged: the same")
            let kept = (try? FileManager.default.contentsOfDirectory(atPath: folder.path + "/.jot"))?.first { $0.hasPrefix("index.unreadable") }
            equal(kept.flatMap { contents(file(folder, ".jot/" + $0)) }, "{ half an ind", "with the damaged one kept")
        }
        withScratchFolder { folder in
            let lib = library(folder)
            let notes = [Note(text: "one")]
            _ = lib.save(notes)
            let old = try! Data(contentsOf: index(folder))
            _ = lib.save([Note(id: notes[0].id, text: "one, longer"), Note(text: "two")])
            // Stopped after writing the files and before writing the index.
            try! old.write(to: index(folder))
            let loaded = library(folder).load().notes!
            equal(loaded.map(\.text), ["one, longer", "two"], "a crash before the index is written loses nothing")
            equal(loaded[0].id, notes[0].id, "and the known note is still itself")
            try? FileManager.default.removeItem(at: index(folder))
            _ = lib.save([Note(id: notes[0].id, text: "one, longer")])
            check(FileManager.default.fileExists(atPath: index(folder).path), "an index removed while open is written again")
        }
    }

    suite("library: two files with the same text are two notes") {
        withScratchFolder { folder in
            let lib = library(folder)
            let notes = [Note(text: "same"), Note(text: "same")]
            _ = lib.save(notes)
            equal(files(folder), ["same 2.md", "same.md"], "two files")
            equal(library(folder).load().notes, notes, "two notes, not mixed up")
            overwrite(file(folder, "copy.md"), "same")
            let outcome = lib.check(notes)
            equal(outcome.notes?.count, 3, "a copy made in Finder is a third")
            equal(Set(outcome.notes!.map(\.id)).count, 3, "with an id of its own")
            try? FileManager.default.moveItem(at: file(folder, "same.md"), to: file(folder, "moved.md"))
            let moved = lib.check(outcome.notes!)
            check(moved.notes == nil, "renaming one of them changes no note")
            equal(lib.fileNames[notes[0].id], "moved.md", "and it is that one that moved")
        }
        withScratchFolder { folder in
            let twin = Note(text: "one")
            let lib = library(folder)
            let outcome = lib.save([twin, Note(id: twin.id, text: "two")])
            equal(files(folder), ["one.md", "two.md"], "two notes under one id do not share a file")
            check(outcome.notes?[1].id != twin.id, "the second gets an id")
        }
    }

    suite("library: a folder that is not there is not a folder without notes") {
        withScratchFolder { base in
            let folder = base.appendingPathComponent("Disk/Notes")
            try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let lib = library(folder)
            var notes = [Note(text: "one"), Note(text: "two")]
            _ = lib.save(notes)
            let away = base.appendingPathComponent("away")
            try! FileManager.default.moveItem(at: base.appendingPathComponent("Disk"), to: away)
            var outcome = lib.check(notes, now: long)
            check(!outcome.isAvailable && outcome.notes == nil && outcome.removed.isEmpty, "unplugged: the notes stay")
            notes[0].text = "one, edited"
            notes.append(Note(text: "three"))
            outcome = lib.save(notes)
            check(!outcome.saved, "saving says it failed")
            equal(outcome.unsaved.map(\.note.text), ["one, edited", "three"], "and names what is only in memory")
            check(!FileManager.default.fileExists(atPath: folder.path), "the folder is not made in its place")

            try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            outcome = lib.save(notes)
            check(!outcome.isAvailable && files(folder).isEmpty, "an empty mount point is not it either")
            check(!lib.check(notes, now: long).isAvailable, "nor when looking")

            try! FileManager.default.removeItem(at: base.appendingPathComponent("Disk"))
            try! FileManager.default.moveItem(at: away, to: base.appendingPathComponent("Disk"))
            check(lib.save(notes).saved, "plugged in again, it saves")
            equal(library(folder).load().notes?.map(\.text), ["one, edited", "two", "three"], "everything")

            chmod(folder.path, 0)
            check(!lib.check(notes, now: long).isAvailable, "permission lost: the same")
            chmod(folder.path, 0o755)
            check(lib.check(notes).isAvailable && lib.check(notes).notes == nil, "and given back")
        }
        withScratchFolder { base in
            let folder = base.appendingPathComponent("Notes")
            let lib = library(folder, creates: true)
            let notes = [Note(text: "one"), Note(text: "two")]
            _ = lib.save(notes)
            try! FileManager.default.removeItem(at: folder)
            check(lib.save(notes).saved, "Jot's own folder is made again")
            equal(library(folder).load().notes, notes, "with every note in it, not only the changed ones")
        }
    }

    suite("library: files go only when told to") {
        withScratchFolder { folder in
            let lib = library(folder)
            let notes = [Note(text: "one"), Note(text: "two"), Note(text: "three")]
            _ = lib.save(notes)
            _ = lib.save([])
            equal(files(folder).count, 3, "an empty list removes nothing")
            equal(lib.check([]).notes, notes, "and the notes come back")
            _ = lib.save(Array(notes.dropFirst()), deleting: [notes[0].id])
            equal(files(folder), ["three.md", "two.md"], "a named one goes")
            _ = lib.save(notes)
            equal(files(folder), ["one.md", "three.md", "two.md"], "and put back it has the same name")
            overwrite(file(folder, "one.md"), "one, changed since")
            let outcome = lib.save(Array(notes.dropFirst()), deleting: [notes[0].id])
            equal(contents(file(folder, "one.md")), "one, changed since", "a file changed since is not what was deleted")
            check(outcome.notes?.contains { $0.text == "one, changed since" } == true, "so it stays a note")
        }
    }

    suite("library: the file stays the user's own") {
        withScratchFolder { folder in
            let lib = library(folder)
            var notes = [Note(text: "tagged")]
            _ = lib.save(notes)
            let url = file(folder, "tagged.md")
            setxattr(url.path, "com.example.tag", "red", 3, 0, 0)
            let made = Date(timeIntervalSince1970: 1_000_000_000)
            try! FileManager.default.setAttributes([.creationDate: made, .posixPermissions: 0o600], ofItemAtPath: url.path)
            notes[0].text = "tagged, edited"
            _ = lib.save(notes)
            equal(getxattr(url.path, "com.example.tag", nil, 0, 0, 0), 3, "tags survive an edit")
            let attributes = try! FileManager.default.attributesOfItem(atPath: url.path)
            equal(attributes[.creationDate] as? Date, made, "so does the creation date")
            equal(attributes[.posixPermissions] as? Int, 0o600, "and the permissions")

            let elsewhere = file(folder, "real.txt")
            overwrite(elsewhere, "linked")
            try! FileManager.default.createSymbolicLink(at: file(folder, "link.md"), withDestinationURL: elsewhere)
            notes = lib.check(notes).notes!
            notes[1].text = "linked, edited"
            check(lib.save(notes).saved, "a link can be edited")
            equal(contents(elsewhere), "linked, edited", "through to what it points at")
        }
    }

    suite("library: the app and the command-line tool on one folder") {
        withScratchFolder { folder in
            let app = library(folder)
            var notes = [Note(text: "one"), Note(text: "two")]
            _ = app.save(notes)

            let tool = library(folder)
            var theirs = tool.load().notes!
            theirs[1].pin = 4
            let today = Note(text: "# Today", daily: "2026-12-24")
            _ = tool.save(theirs + [today])

            notes[0].text = "one, edited in the app"
            let outcome = app.save(notes)
            equal(outcome.notes?.last, today, "the app takes the tool's note with its id and date")
            equal(outcome.notes?[1].pin, 4, "and the pin it set")
            equal(library(folder).load().notes, outcome.notes, "and neither undoes the other")
        }
    }

    suite("library: a thousand notes") {
        withScratchFolder { folder in
            let lib = library(folder)
            var notes = (0..<1000).map { Note(text: "Untitled idea\nnumber \($0)") }
            _ = lib.save(notes)
            equal(files(folder).count, 1000, "all written")
            func milliseconds(_ body: () -> Void) -> Double {
                let start = Date(); body(); return Date().timeIntervalSince(start) * 1000
            }
            notes[500].text += " x"
            let save = milliseconds { _ = lib.save(notes) }
            let look = milliseconds { _ = lib.check(notes) }
            let load = milliseconds { _ = library(folder).load() }
            print("       save \(Int(save)) ms, check \(Int(look)) ms, load \(Int(load)) ms")
            check(save < 250, "saving one edit does not depend on the rest")
        }
    }
}
