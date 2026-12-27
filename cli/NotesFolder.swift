import Foundation

/// Why a command could not be carried out, with the code `jot` exits with.
struct Failure: Error, Equatable {
    enum Code: Int32 {
        case notFound = 1
        case ambiguous = 2
        // These four are the usual ones from sysexits.h.
        case usage = 64
        case unavailable = 69
        case notSaved = 74
        /// Also when iCloud has not downloaded what the command needs.
        case busy = 75
    }
    var code: Code
    var message: String

    init(_ code: Code, _ message: String) {
        self.code = code
        self.message = message
    }
}

/// The notes on disk, as the command-line tool uses them.
///
/// `NoteStore` does the reading and writing. This decides when not to: anything
/// that would have to move, rebuild or merge notes is the app's to do, where
/// the user can see what happened.
struct NotesFolder {
    /// `notes.json`, which everything else is found from. See `NoteStore`.
    let notesFile: URL
    /// How long to wait for notes that are only in iCloud.
    var patience: TimeInterval = 10
    /// Called once if that takes long enough for somebody to wonder.
    var onWait: () -> Void = {}

    struct Contents {
        var notes: [Note]
        /// How many more there are that iCloud has not downloaded.
        var downloading = 0
        let store: NoteStore
        /// Something the user should know that did not stop the command.
        var warning: String?
    }

    // MARK: - Reading and changing

    func read() throws -> Contents {
        waitForCloud(try locate())
        return try load()
    }

    /// Loads, lets `body` change the list, and saves, all under the folder's
    /// lock: the app cannot save in between, so what `body` saw is what it
    /// changes. Returns the note `body` picked, as it was saved.
    ///
    /// `body` is also told how many notes are missing from the list because
    /// iCloud has not downloaded them.
    ///
    /// Read any input before calling this. The app waits for the lock too.
    func change(_ body: (inout [Note], _ downloading: Int) throws -> Note) throws -> (note: Note, contents: Contents) {
        for _ in 0..<3 {
            let folder = try locate()
            // Before taking the lock, or the app could not save meanwhile.
            waitForCloud(folder)
            let done: (Note, Contents)? = try NoteLibrary.exclusively(folder) { isLocked in
                guard isLocked else {
                    throw Failure(.busy, "something else is using the notes folder. Nothing was changed; try again.")
                }
                // Moved to another folder while this waited.
                guard try locate() == folder else { return nil }
                var contents = try load()
                let note = try body(&contents.notes, contents.downloading)
                return (try save(note, in: &contents), contents)
            }
            if let done { return done }
        }
        throw Failure(.busy, "the notes folder is being moved. Nothing was changed; try again.")
    }

    /// macOS can take a file in iCloud Drive off this Mac to save space.
    /// Asks for the ones that are gone and gives them a moment to arrive.
    private func waitForCloud(_ folder: URL) {
        let library = NoteLibrary(folder: folder, createsFolder: false)
        guard library.isWaitingForCloud(asking: true) else { return }
        let start = ProcessInfo.processInfo.systemUptime
        var hasSaid = false
        while true {
            let waited = ProcessInfo.processInfo.systemUptime - start
            guard waited < patience else { return }
            if waited > 1, !hasSaid { hasSaid = true; onWait() }
            usleep(100_000)
            if !library.isWaitingForCloud(asking: false) { return }
        }
    }

    private func load() throws -> Contents {
        let store = NoteStore(fileURL: notesFile, allowsLegacyMigration: false)
        let notes = store.load(backingUp: false).filter { !$0.isBlank }
        if case .folderUnavailable(let path)? = store.problem {
            // Without its index the folder is not opened at all.
            guard !NoteLibrary(folder: URL(fileURLWithPath: path, isDirectory: true), createsFolder: false)
                .isWaitingForCloud(asking: true) else {
                throw Failure(.busy, "your notes are still downloading from iCloud. Nothing was changed; try again in a moment.")
            }
            throw Self.cannotOpen(path)
        }
        guard store.notesFolder != nil else { throw Self.openJotFirst }
        return Contents(notes: notes, downloading: store.downloading.count, store: store, warning: store.problem?.message)
    }

    private func save(_ note: Note, in contents: inout Contents) throws -> Note {
        let outcome = contents.store.persist(contents.notes)
        contents.notes = (outcome.notes ?? contents.notes).filter { !$0.isBlank }
        guard outcome.isAvailable, !outcome.unsaved.contains(where: { $0.note.id == note.id }) else {
            throw Failure(.notSaved, "“\(note.menuTitle)” couldn't be saved to the notes folder. "
                + "The text is in unsaved-notes.json in \(notesFile.deletingLastPathComponent().path), and Jot adds it once it can.")
        }
        guard outcome.saved else {
            throw Failure(.notSaved, "the text was saved, but Jot's list of notes couldn't be updated.")
        }
        contents.warning = contents.store.problem?.message
        // Another editor changed the file in the last few milliseconds, and
        // what was to be saved is now a note beside it.
        let id = outcome.conflicts[note.id] ?? note.id
        return contents.notes.first { $0.id == id } ?? note
    }

    // MARK: - Which folder, and whether to touch it

    /// What `NoteStore` records once the notes are in a folder.
    private struct Location: Decodable {
        var folder: String?
        var notesFile: String
    }

    /// The folder the notes are in. Changes nothing, and throws wherever
    /// loading would do more than load.
    func locate() throws -> URL {
        let directory = notesFile.deletingLastPathComponent()
        let record = directory.appendingPathComponent("notes-folder.json")
        let usual = directory.appendingPathComponent("Notes", isDirectory: true)
        let files = FileManager.default

        guard files.fileExists(atPath: record.path) else {
            guard !hasOldNotes else { throw Self.openJotFirst }
            if files.fileExists(atPath: usual.path) { try Self.checkReadable(usual) }
            return usual
        }
        guard let data = try? Data(contentsOf: record),
              let location = try? JSONDecoder().decode(Location.self, from: data)
        else {
            throw Failure(.unavailable, "Jot lost track of which folder your notes are in. "
                + "Open Jot and choose it in Settings, then try again.")
        }
        // The rule `NoteStore` has for copies made for a test run.
        if ProcessInfo.processInfo.environment["JOT_NOTES_FILE"] != nil,
           location.folder != nil, location.notesFile != notesFile.path { throw Self.openJotFirst }

        let folder = location.folder.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? usual
        try Self.checkReadable(folder)
        // Emptied, or a disk that is not there. The app puts notes back from
        // memory or a backup, and has the newer text of the two.
        guard NoteLibrary.hasIndex(in: folder) || !NoteLibrary.markdownFiles(in: folder).isEmpty else {
            throw Self.cannotOpen(folder.path)
        }
        return folder
    }

    private static func checkReadable(_ folder: URL) throws {
        guard (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) != nil else {
            throw cannotOpen(folder.path)
        }
    }

    /// Notes from before 2.0 that only the app may move.
    private var hasOldNotes: Bool {
        let directory = notesFile.deletingLastPathComponent()
        // Under the app's first name. Making the new directory would stop the
        // app from ever moving the old one.
        if directory.lastPathComponent == "Jot", !FileManager.default.fileExists(atPath: directory.path),
           FileManager.default.fileExists(atPath: directory.deletingLastPathComponent().appendingPathComponent("StickyNotes").path) {
            return true
        }
        if NoteStore.hasLegacyNotes { return true }
        guard FileManager.default.fileExists(atPath: notesFile.path) else { return false }
        guard let data = try? Data(contentsOf: notesFile) else { return true }
        if data.isEmpty { return false }
        // Blank notes are nothing to move. A file that does not decode might
        // be anything.
        if let notes = try? JSONDecoder().decode([Note].self, from: data) { return notes.contains { !$0.isBlank } }
        return true
    }

    private static let openJotFirst = Failure(
        .unavailable, "your notes haven't been moved into a notes folder yet. Open Jot once, then try again.")

    private static func cannotOpen(_ path: String) -> Failure {
        Failure(.unavailable, "can't open the notes folder at \(path). Open Jot to see what's wrong.")
    }
}
