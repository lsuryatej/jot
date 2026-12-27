import Foundation

// The `jot` command, called in this process with a folder and input of its
// own. tests/cli-check.sh runs the real thing, several at once.

func runCommandLineTests() {
    let files = FileManager.default
    let noon = ISO8601DateFormatter().date(from: "2026-12-24T12:00:00Z")!
    let today = DailyNote.key(for: noon, calendar: .current)
    let heading = DailyNote.text(for: noon, calendar: .current, locale: .current)

    /// Runs `jot` on the store in `base`. The override is set for every run and
    /// checked first, so that no mistake in here can reach real notes.
    func jot(
        _ base: URL, _ arguments: String..., input: Data? = nil, width: Int? = nil, at date: Date? = nil, patience: TimeInterval = 0
    ) -> JotCommand.Result {
        let file = base.appendingPathComponent("notes.json")
        let before = getenv("JOT_NOTES_FILE").map { String(cString: $0) }
        setenv("JOT_NOTES_FILE", file.path, 1)
        defer { if let before { setenv("JOT_NOTES_FILE", before, 1) } else { unsetenv("JOT_NOTES_FILE") } }
        let temporary = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath().path
        guard NoteStore.defaultFileURL() == file, file.resolvingSymlinksInPath().path.hasPrefix(temporary) else {
            fatalError("jot was about to run outside the temporary folder: \(file.path)")
        }
        return JotCommand(
            folder: NotesFolder(notesFile: NoteStore.defaultFileURL(), patience: patience), now: date ?? noon, width: width,
            readInput: { _ in input },
            link: CommandLink(executable: base.appendingPathComponent("Jot.app/Contents/Helpers/jot"), home: base),
            version: "2.0").run(arguments)
    }
    func store(_ base: URL) -> NoteStore {
        NoteStore(fileURL: base.appendingPathComponent("notes.json"), allowsLegacyMigration: false)
    }
    func texts(_ base: URL) -> [String] { store(base).load(backingUp: false).map(\.text) }
    func json(_ result: JotCommand.Result) -> Any? { try? JSONSerialization.jsonObject(with: Data(result.output.utf8)) }

    suite("jot: writing") {
        withScratchFolder { base in
            equal(jot(base, "list"), .init(errors: "No notes yet.\n"), "nothing there yet")
            check(!files.fileExists(atPath: base.path + "/Notes"), "and looking makes nothing")
            equal(jot(base, "new", "#", "Groceries"), .init(output: "New note: Groceries\n"), "a first note, without the app")
            equal(jot(base, "add", "Groceries", "- milk"), .init(output: "Added to: Groceries\n"), "a line that starts with a dash")
            _ = jot(base, "add", "Groceries", input: Data("- eggs\n- tea\n".utf8))
            equal(texts(base), ["# Groceries\n- milk\n- eggs\n- tea"], "piped text loses only its last line ending")
            _ = jot(base, "new", "-", input: Data("from - \n\n".utf8))
            _ = jot(base, "new", "---")
            _ = jot(base, "new", "--", "--json is an option")
            equal(Array(texts(base).dropFirst()), ["from - \n", "---", "--json is an option"], "text is taken as it is, at the end of the list")
            let before = texts(base)
            equal(jot(base, "new").code, 64, "no text")
            equal(jot(base, "new", " ").code, 64, "blank text")
            equal(jot(base, "add", "Groceries", input: Data([0xFF, 0xD8, 0xFF])).code, 64, "a picture is not text")
            equal(jot(base, "new", "--jsn", "x").code, 64, "a mistyped option is not text")
            equal(jot(base, "10"), .init(errors: "jot: there is no command “10”. Try `jot help`. For the jot that comes with macOS, use /usr/bin/jot.\n", code: 64), "somebody who wanted the other jot")
            equal(texts(base), before, "none of which wrote anything")
        }
    }

    suite("jot: which note") {
        withScratchFolder { base in
            let notes = ["Groceries", "Grouting", "Rent maths", "groceries", "2", "2026 plans", "Café"].map { Note(text: $0) }
            _ = store(base).save(notes)
            func found(_ name: String) -> String { let shown = jot(base, "show", name); return shown.code == 0 ? shown.output : "\(shown.code)" }
            equal(found("rent"), "Rent maths", "the start of a title")
            equal(found("RENT MATHS"), "Rent maths", "in any case")
            equal(found("maths"), "1", "but not the middle of one")
            equal(found("3"), "Rent maths", "a number from the list")
            equal(found("2026"), "2026 plans", "a number too high for the list is a title")
            equal(found("2"), "2", "a number that is also a title: both fit")
            equal(found("5"), "2", "that note by its number")
            equal(found("Groceries"), "2", "two with one title")
            equal(found("gro"), "2", "several that start so")
            equal(found(notes[3].id.uuidString.lowercased()), "groceries", "an id settles it")
            equal(found(UUID().uuidString), "1", "an unknown id")
            equal(found(""), "64", "an empty name is not every note")
            let refused = jot(base, "add", "gro", "x")
            equal(refused.code, 2, "writing to one of several")
            check(refused.errors.contains(notes[1].id.uuidString) && refused.output.isEmpty, "lists them on standard error")
            equal(texts(base), notes.map(\.text), "and changes nothing")
        }
    }

    suite("jot: output") {
        withScratchFolder { base in
            _ = store(base).save([Note(text: "Tabs\there\u{1B}[31m\n  red  \nRED"), Note(text: "two\n", pin: 4, daily: "2026-01-02")])
            equal(jot(base, "list").output, "1\tTabs here [31m\n2\ttwo\n", "one line each, nothing a terminal would act on")
            equal(jot(base, "list", width: 9).output, "1  Tabs …\n2  two\n", "cut to a window")
            equal(jot(base, "show", "1").output, "Tabs\there\u{1B}[31m\n  red  \nRED", "a note is printed as it is")
            equal(jot(base, "show", "1", width: 80).output.last, "\n", "with a line ending for a person")
            equal(jot(base, "search", "red").output, "1\tTabs here [31m\t2\tred\n1\tTabs here [31m\t3\tRED\n", "every line that matches")
            equal(jot(base, "search", "zzz"), .init(code: 1), "nothing matches")
            equal(jot(base, "search", "zzz", "--json"), .init(output: "[\n\n]\n", code: 1), "nothing, as JSON")
            let item = (json(jot(base, "list", "--json")) as? [[String: Any]])?.last
            equal(item?["title"] as? String, "two", "JSON: title")
            equal(item?["pin"] as? Int, 4, "pin")
            equal(item?["daily"] as? String, "2026-01-02", "day")
            equal(item?["number"] as? Int, 2, "number")
            equal((item?["file"] as? String).map { contents(URL(fileURLWithPath: $0)) }, "two\n", "and file")
            check(item?["text"] == nil, "the list leaves the text out")
            equal((json(jot(base, "show", "two", "--json")) as? [String: Any])?["text"] as? String, "two\n", "show has it")
            equal((json(jot(base, "new", "--json", "three")) as? [String: Any])?["number"] as? Int, 3, "writing can answer in JSON too")
        }
    }

    suite("jot: today") {
        withScratchFolder { base in
            equal(jot(base, "today").code, 1, "none yet, and asking does not make one")
            check(!files.fileExists(atPath: base.path + "/Notes"), "nothing written")
            _ = jot(base, "today", "first")
            equal(texts(base), [heading + "first"], "made with its heading")
            equal(store(base).load().first?.daily, today, "and its date")
            var notes = store(base).load()
            notes[0].text = "Christmas Eve"
            _ = store(base).save(notes)
            _ = jot(base, "today", input: Data("second\n".utf8))
            equal(jot(base, "today").output, "Christmas Eve\nsecond", "found by its date after the heading was edited")
            _ = jot(base, "today", "next day", at: noon.addingTimeInterval(86_400))
            equal(texts(base).count, 2, "another day, another note")
        }
    }

    // MARK: - When not to touch anything

    suite("jot: notes only the app may move") {
        withScratchFolder { base in
            let old = base.appendingPathComponent("notes.json")
            func refused(_ label: String) {
                let before = try? files.subpathsOfDirectory(atPath: base.path).sorted()
                for command in [["new", "x"], ["list"], ["today", "x"]] {
                    let result = command.count == 1 ? jot(base, command[0]) : jot(base, command[0], command[1])
                    check(result.code == 69 && result.errors.contains("Open Jot"), "\(label): \(command[0])")
                }
                equal(try? files.subpathsOfDirectory(atPath: base.path).sorted(), before, "\(label): nothing made or moved")
            }
            try! JSONEncoder().encode([Note(text: "from 1.7")]).write(to: old)
            refused("1.7's file")
            overwrite(old, "[\"from 1.0\"]")
            refused("an older shape")
            overwrite(old, "damaged")
            refused("a damaged one")
            equal(contents(old), "damaged", "left where it was")
            try! JSONEncoder().encode([Note()]).write(to: old)
            equal(jot(base, "new", "x").code, 0, "a blank one is nothing to move")

            overwrite(base.appendingPathComponent("notes-folder.json"), "damaged")
            refused("a damaged record of the folder")
        }
        withScratchFolder { base in
            try! files.createDirectory(at: base.appendingPathComponent("StickyNotes"), withIntermediateDirectories: true)
            equal(jot(base.appendingPathComponent("Jot"), "new", "x").code, 69, "notes under the app's first name")
            check(!files.fileExists(atPath: base.path + "/Jot"), "whose move is not blocked")
        }
    }

    suite("jot: a folder that is not there") {
        withScratchFolder { base in
            let chosen = base.appendingPathComponent("chosen")
            try! files.createDirectory(at: chosen, withIntermediateDirectories: true)
            let app = store(base)
            _ = app.load()
            _ = try! app.moveNotesFolder(to: chosen, notes: [Note(text: "one")])
            equal(jot(base, "add", "one", "more").code, 0, "a folder the user chose is found")
            equal(contents(chosen.appendingPathComponent("one.md")), "one\nmore", "and written to")
            app.refreshBackup(of: app.load())

            try! files.moveItem(at: chosen, to: base.appendingPathComponent("away"))
            equal(jot(base, "new", "x").code, 69, "gone")
            check(!files.fileExists(atPath: chosen.path), "and not made again")
            try! files.createDirectory(at: chosen, withIntermediateDirectories: true)
            equal(jot(base, "list").code, 69, "an empty folder where notes were is not “no notes”")
            equal(try? files.contentsOfDirectory(atPath: chosen.path), [], "nor filled from a backup")
        }
    }

    suite("jot: notes iCloud has not downloaded") {
        withScratchFolder { base in
            let folder = base.appendingPathComponent("Notes")
            let notes = [Note(text: "one"), Note(text: "two"), Note(text: heading + "first", daily: today)]
            _ = store(base).save(notes)
            /// What iCloud leaves in place of a file it has removed.
            func placeholder(_ name: String) -> URL { folder.appendingPathComponent(".\(name).icloud") }
            func remove(_ name: String) {
                try! files.moveItem(at: folder.appendingPathComponent(name), to: base.appendingPathComponent(name))
                overwrite(placeholder(name), "")
            }
            func bringBack(_ name: String) {
                try! files.moveItem(at: base.appendingPathComponent(name), to: folder.appendingPathComponent(name))
                try! files.removeItem(at: placeholder(name))
            }
            let names = try! files.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".md") }.sorted()
            let daily = names.first { $0 != "one.md" && $0 != "two.md" }!

            remove("two.md")
            remove(daily)
            for command in [["show", "two"], ["show", "one"], ["show", "1"], ["add", "two", "x"], ["add", "one", "x"], ["today"], ["today", "x"]] {
                let result = command.count == 1 ? jot(base, command[0])
                    : command.count == 2 ? jot(base, command[0], command[1]) : jot(base, command[0], command[1], command[2])
                equal(result.code, 75, "\(command.joined(separator: " ")): try again")
                check(result.errors.contains("downloading from iCloud") && result.output.isEmpty, "and why")
            }
            equal(try! files.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".md") }, ["one.md"], "no second note for today")
            equal(contents(folder.appendingPathComponent("one.md")), "one", "and nothing added to a guess")
            equal(jot(base, "show", notes[0].id.uuidString).output, "one", "an id cannot mean another note")
            equal(jot(base, "show", notes[1].id.uuidString).code, 75, "one that is not here yet is not unknown")
            let list = jot(base, "list")
            equal(list.output, "1\tone\n", "the list has what is here")
            equal(list.code, 75, "and says it is not all")
            equal(jot(base, "search", "one").code, 75, "so does a search")
            equal(jot(base, "search", "zzz").code, 75, "which cannot say there is nothing")
            equal(jot(base, "new", "three").code, 0, "a new note needs none of the others")

            remove("one.md")
            remove("three.md")
            let none = jot(base, "list")
            check(none.code == 75 && !none.errors.contains("No notes yet"), "none here is not “no notes”")

            // They arrive while the command waits.
            Thread.detachNewThread {
                usleep(400_000)
                for name in ["one.md", "two.md", "three.md", daily] { bringBack(name) }
            }
            let start = Date()
            equal(jot(base, "today", "second", patience: 20).code, 0, "it waits for them")
            check(Date().timeIntervalSince(start) < 10, "and no longer than it has to")
            equal(texts(base), ["one", "two", heading + "first\nsecond", "three"], "the same note for today, everything in its place")
        }
    }

    // MARK: - Beside the app

    suite("jot: the app sees what it wrote") {
        withScratchFolder { base in
            _ = store(base).save([Note(text: "one"), Note(text: "two")])
            let app = NotesManager(store: store(base), saveDebounce: 60, reminderScheduler: SpyReminderScheduler())
            _ = jot(base, "add", "one", "from jot")
            _ = jot(base, "today", "from jot")
            app.checkForExternalChanges()
            equal(app.notes.map(\.text), ["one\nfrom jot", "two", heading + "from jot"], "all of it")
            equal(app.notes.last?.daily, today, "the day too")

            app.currentIndex = 1
            app.currentText = "two, being typed"
            _ = jot(base, "add", "two", "from jot")
            app.flush()
            equal(Set(app.notes.map(\.text)).intersection(["two\nfrom jot", "two, being typed"]).count, 2, "both, when both changed one note")
            equal(app.currentText, "two, being typed", "with what is being typed still on screen")
            equal(texts(base), app.notes.map(\.text), "and on disk")
        }
    }

    suite("jot today, with today's note already open in the app") {
        withScratchFolder { base in
            _ = store(base).save([Note(text: "one")])
            let app = NotesManager(store: store(base), saveDebounce: 60, reminderScheduler: SpyReminderScheduler())
            app.openDailyNote(on: noon)
            _ = jot(base, "today", "from jot")
            app.checkForExternalChanges()
            app.flush()
            check(app.notes.contains { $0.text.hasSuffix("from jot") }, "the app has what the tool wrote")
            app.currentIndex = 0
            app.flush()
            equal(store(base).load().filter { $0.daily == today }.map(\.text), [heading + "from jot"], "which stays today's note, since the app's was untouched")
            _ = jot(base, "today", "more")
            equal(texts(base).count, 2, "so the next line goes there too")
        }
    }

    suite("jot: a folder in use by something else") {
        withScratchFolder { base in
            _ = jot(base, "new", "one")
            let holding = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0), done = DispatchSemaphore(value: 0)
            Thread.detachNewThread {
                NoteLibrary.exclusively(base.appendingPathComponent("Notes")) { _ in holding.signal(); release.wait() }
                done.signal()
            }
            holding.wait()
            equal(jot(base, "add", "one", "x").code, 75, "says so")
            equal(contents(base.appendingPathComponent("Notes/one.md")), "one", "rather than write without the lock")
            check(store(base).save([Note(text: "two")]), "the app goes ahead after two seconds")
            release.signal(); done.wait()
            equal(jot(base, "add", "one", "x").code, 0, "and it works again afterwards")
        }
    }

    suite("jot: a note added while the folder is being moved") {
        withScratchFolder { base in
            let chosen = base.appendingPathComponent("chosen")
            try! files.createDirectory(at: chosen, withIntermediateDirectories: true)
            let app = store(base)
            let notes = [Note(text: "one")]
            _ = app.load()
            _ = app.save(notes)
            let done = DispatchSemaphore(value: 0)
            var folderWhenAdded: String?
            app.willVerify = { _ in
                // Halfway through the move, from what would be another process.
                Thread.detachNewThread {
                    let tool = NotesFolder(notesFile: base.appendingPathComponent("notes.json"))
                    folderWhenAdded = try? tool.change { notes, _ in notes.append(Note(text: "late")); return notes.last! }.contents.store.notesFolder?.path
                    done.signal()
                }
                usleep(200_000)
            }
            _ = try! app.moveNotesFolder(to: chosen, notes: notes)
            done.wait()
            equal(folderWhenAdded, chosen.path, "it waits, and goes to the new folder")
            equal(Set(texts(base)), ["one", "late"], "not into the one left behind")
        }
    }

    suite("text neither the app nor the tool could save") {
        withScratchFolder { base in
            let notes = [Note(text: "one")]
            let app = store(base), tool = store(base)
            _ = app.load(); _ = app.save(notes); _ = tool.load()
            let folder = base.appendingPathComponent("Notes")
            for path in [folder.path + "/.jot", folder.path] { chmod(path, 0o500) }
            check(!app.save([Note(id: notes[0].id, text: "one, typed")]), "the app cannot save")
            check(!tool.save([Note(id: notes[0].id, text: "one\nadded"), Note(text: "new")]), "nor the tool")
            for path in [folder.path, folder.path + "/.jot"] { chmod(path, 0o700) }
            check(app.save([Note(id: notes[0].id, text: "one, typed")]), "then the app can")
            equal(Set(texts(base)), ["one, typed", "one\nadded", "new"], "and does not throw away the tool's")
        }
    }

    // MARK: - Installing

    suite("jot install-cli") {
        withScratchFolder { base in
            let tool = base.appendingPathComponent("Jot.app/Contents/Helpers/jot")
            let bin = base.appendingPathComponent("bin")
            try! files.createDirectory(at: bin, withIntermediateDirectories: true)
            func link(_ path: [String]? = nil, shared: String = "/nonexistent", from executable: URL? = nil) -> CommandLink {
                CommandLink(executable: executable ?? tool, home: base, path: path, shared: shared)
            }
            func target(_ url: URL) -> String? { try? files.destinationOfSymbolicLink(atPath: url.path) }

            _ = try! link().install(at: bin.path)
            equal(target(bin.appendingPathComponent("jot")), tool.path, "a link in a folder")
            check((try? link().install(at: bin.path))?.contains("already") == true, "twice is fine")
            _ = try! link(from: base.appendingPathComponent("New/Jot.app/Contents/Helpers/jot")).install(at: bin.path)
            equal(target(bin.appendingPathComponent("jot")), base.path + "/New/Jot.app/Contents/Helpers/jot", "Jot was moved")
            _ = try! link().install(at: bin.path + "/jotnotes")
            equal(target(bin.appendingPathComponent("jotnotes")), tool.path, "under another name")

            overwrite(bin.appendingPathComponent("taken"), "mine")
            check((try? link().install(at: bin.path + "/taken")) == nil, "a file is not replaced")
            equal(contents(bin.appendingPathComponent("taken")), "mine", "or touched")
            try! files.createSymbolicLink(atPath: bin.path + "/other", withDestinationPath: "/usr/bin/true")
            check((try? link().install(at: bin.path + "/other")) == nil, "nor somebody else's link")
            equal(target(bin.appendingPathComponent("other")), "/usr/bin/true", "or touched")
            check((try? link().install(at: base.path + "/none/jot")) == nil, "a folder that is not there is not made")
            check((try? link(from: URL(fileURLWithPath: "/private/var/AppTranslocation/1/Jot.app/Contents/Helpers/jot")).install(at: bin.path)) == nil, "nothing that is gone tomorrow")

            equal(jot(base, "install-cli", bin.path + "/taken").code, 64, "the command says which kind of mistake it was")
            chmod(bin.path, 0o500)
            equal(jot(base, "install-cli", bin.path + "/new").code, 74, "and when the folder would not take it")
            chmod(bin.path, 0o700)

            let app = base.appendingPathComponent("Built/Jot.app"), helpers = app.appendingPathComponent("Contents/Helpers")
            try! files.createDirectory(at: helpers, withIntermediateDirectories: true)
            check(Bundle(url: app).map { CommandLink.inApp($0) == nil } == true, "an app without the tool offers nothing")
            overwrite(helpers.appendingPathComponent("jot"), "")
            chmod(helpers.path + "/jot", 0o755)
            equal(Bundle(url: app).flatMap { CommandLink.inApp($0) }?.executable.path, helpers.path + "/jot", "one with it links to its own")

            let own = base.path + "/.local/bin"
            let advice = try! link(["/usr/bin", own]).install(at: nil)
            equal(target(URL(fileURLWithPath: own + "/jot")), tool.path, "without a place: the user's own folder")
            check(advice.contains("export PATH=\"\(own):$PATH\""), "says what to do when macOS's jot comes first")
            check(try! !link([own, "/usr/bin"]).install(at: nil).contains("export"), "and not when it does not")
            _ = try! link(shared: bin.path).install(at: nil)
            equal(target(bin.appendingPathComponent("jot")), tool.path, "or the shared one where that can be written")
        }
    }
}
