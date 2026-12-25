import Foundation

/// Where notes are kept, and everything that guards them: which folder is in
/// use, the move from 1.7's `notes.json`, the dated backups, and text that
/// could not be written.
///
/// Reading and writing the folder itself is `NoteLibrary`'s job. `notes.json`
/// is only written while there is no folder, which after 1.7 means a move that
/// did not check out. Once the notes are in a folder it is never written, so
/// going back to 1.7 finds them as they were. What 1.7 writes there after that
/// is added to the folder at the next launch.
///
/// Free of AppKit, like `NoteLibrary`, and for the same reason.
final class NoteStore {
    private let fileURL: URL

    private enum Mode {
        case unopened
        case folder
        /// Still on `notes.json`.
        case notesFile
    }

    private var mode = Mode.unopened
    private var library: NoteLibrary?
    /// False while the folder could not be read since launch, so that what is
    /// in memory is not taken for what is on disk.
    private var isOpen = false
    /// Whether `notes-folder.json` is known to be there.
    private var isLocationSaved = false
    /// `notes-folder.json` is there and says nothing Jot can read. The notes
    /// may be in a folder it named, so the one in use now is a guess: it is
    /// not put on record, and the user is told, until they choose a folder.
    private var isLocationLost = false
    /// Hashes of every text `notes.json` has held that is not new any more: what
    /// was moved out of it, and what was added since. Nil when not on record.
    private var knownOldTexts: Set<String>?
    private var unreadable: [String] = []
    /// Notes iCloud had not downloaded when the folder was last gone through.
    private(set) var downloading: [String] = []

    /// What the user should know about, if anything. Set by every call that
    /// reads or writes.
    private(set) var problem: StorageProblem?

    /// Called with the new folder after its files are written and before they
    /// are read back. Lets a test damage one.
    var willVerify: ((URL) -> Void)?

    /// The pre-migration `UserDefaults` domain and key.
    private static let legacyDomain = "com.example.StickyNotes"
    private static let legacyKey = "saved_notes"

    /// Notes still waiting in the pre-file `UserDefaults` storage, which
    /// the first load will migrate. Read before anything loads.
    static var hasLegacyNotes: Bool {
        guard ProcessInfo.processInfo.environment["JOT_NOTES_FILE"] == nil else { return false }
        return UserDefaults(suiteName: legacyDomain)?.object(forKey: legacyKey) != nil
    }

    /// `allowsLegacyMigration` exists so tests can point at a temporary file
    /// without silently importing (and then rewriting) the user's real notes.
    private let allowsLegacyMigration: Bool

    init(fileURL: URL = NoteStore.defaultFileURL(), allowsLegacyMigration: Bool = true) {
        self.fileURL = fileURL
        self.allowsLegacyMigration = allowsLegacyMigration
    }

    /// `notes.json`, or wherever `JOT_NOTES_FILE` says. Everything else Jot
    /// stores is found from here, the notes folder included.
    static func defaultFileURL() -> URL {
        // An override so a test run can never be pointed at real notes. Notes
        // were lost during development by seeding fixtures straight into the
        // live file; a scratch path costs nothing and removes the whole class
        // of mistake.
        if let override = ProcessInfo.processInfo.environment["JOT_NOTES_FILE"] {
            return URL(fileURLWithPath: override)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base
            .appendingPathComponent("Jot", isDirectory: true)
            .appendingPathComponent("notes.json", isDirectory: false)
    }

    /// One-time move of the whole storage directory from the app's previous
    /// name. Renaming the app is not supposed to mean losing your notes — a
    /// bundle ID or display-name change is invisible to the person using it,
    /// so the data on disk moves with it. Notes, backups, attachments, the
    /// Apple Notes sync mapping, and the currency cache all move together in
    /// one atomic directory rename rather than being copied file by file.
    ///
    /// `base` is overridable so this is testable without touching the real
    /// Application Support directory.
    @discardableResult
    static func migrateStorageDirectoryIfNeeded(
        in base: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    ) -> Bool {
        let newDir = base.appendingPathComponent("Jot", isDirectory: true)
        let oldDir = base.appendingPathComponent("StickyNotes", isDirectory: true)

        guard !FileManager.default.fileExists(atPath: newDir.path),
              FileManager.default.fileExists(atPath: oldDir.path)
        else { return false }

        do {
            try FileManager.default.moveItem(at: oldDir, to: newDir)
            return true
        } catch {
            NSLog("Jot: could not migrate storage directory from StickyNotes to Jot: \(error.localizedDescription)")
            return false
        }
    }

    /// Whether this Mac has notes from an earlier launch. The folder alone or
    /// the old file alone is enough.
    static var hasStoredNotes: Bool {
        let file = defaultFileURL()
        return FileManager.default.fileExists(atPath: file.path)
            || FileManager.default.fileExists(atPath: locationURL(beside: file).path)
            || NoteLibrary.hasIndex(in: defaultFolder(beside: file))
    }

    // MARK: - Which folder

    /// The folder the app's own notes are in, once they are in one.
    static var activeNotesFolder: URL? {
        guard let active, active.file == defaultFileURL().path else { return nil }
        return active.folder
    }
    private static var active: (file: String, folder: URL)?

    /// Beside `notes.json`, so that whatever redirects one redirects the other
    /// and a development run cannot reach real notes.
    private static func defaultFolder(beside file: URL) -> URL {
        file.deletingLastPathComponent().appendingPathComponent("Notes", isDirectory: true)
    }

    private static func locationURL(beside file: URL) -> URL {
        file.deletingLastPathComponent().appendingPathComponent("notes-folder.json")
    }

    var defaultFolder: URL { Self.defaultFolder(beside: fileURL) }

    /// The folder in use, nil while on `notes.json`.
    var notesFolder: URL? { mode == .folder ? library?.folder : nil }

    /// Says that the notes have been moved out of `notes.json`, and where to.
    /// In a file rather than in the app's preferences so that the command-line
    /// tool finds the same folder.
    private struct Location: Codable {
        var version = 1
        /// Nil for the folder in Application Support.
        var folder: String?
        /// The `notes.json` this was written beside.
        var notesFile: String
        /// `knownOldTexts`.
        var oldTexts: [String]?
    }

    private func readLocation() -> Location? {
        let url = Self.locationURL(beside: fileURL)
        isLocationLost = false
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        guard let data = try? Data(contentsOf: url),
              let location = try? JSONDecoder().decode(Location.self, from: data)
        else {
            // Left where it is: moved aside, the next launch would find no
            // record and take the usual folder for the right one.
            NSLog("Jot: could not read \(url.path)")
            isLocationLost = true
            return nil
        }
        // A copy of somebody's Jot directory made for a test run still names
        // their real folder. Under the override, only believe a file that was
        // written there.
        if ProcessInfo.processInfo.environment["JOT_NOTES_FILE"] != nil,
           location.folder != nil, location.notesFile != fileURL.path { return nil }
        return location
    }

    /// Records the folder Jot settled on by itself.
    private func noteLocation(_ folder: URL) {
        if !isLocationLost { _ = saveLocation(folder) }
    }

    /// Records a folder the user chose, whatever was on record before.
    private func saveLocation(_ folder: URL) -> Bool {
        let isDefault = folder.standardizedFileURL.path == defaultFolder.standardizedFileURL.path
        let location = Location(
            folder: isDefault ? nil : folder.path, notesFile: fileURL.path, oldTexts: knownOldTexts?.sorted())
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let url = Self.locationURL(beside: fileURL)
            try JSONEncoder().encode(location).write(to: url, options: .atomic)
            // Replacing a file keeps its permissions, and they can be what
            // made the last record unreadable.
            if isLocationLost { try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path) }
            isLocationSaved = true
            isLocationLost = false
            if problem == .folderForgotten { problem = nil }
            return true
        } catch {
            NSLog("Jot: could not record the notes folder: \(error)")
            return false
        }
    }

    private func use(_ library: NoteLibrary) {
        self.library = library
        mode = .folder
        Self.active = (fileURL.path, library.folder)
    }

    // MARK: - Loading

    /// Loads notes, moving them out of `notes.json` the first time.
    ///
    /// Always returns at least one (possibly empty) note so `currentIndex` can
    /// never address past the end of the array.
    ///
    /// `backingUp` is for the app's launch. The command-line tool passes
    /// false: ten runs of it would push every older backup out, and notes from
    /// an older Jot are added by the app, which can tell the user.
    func load(backingUp: Bool = true) -> [Note] {
        problem = nil
        isOpen = false
        var notes = open()
        if mode == .folder, isOpen {
            notes = replayUnsaved(into: notes)
            if backingUp { notes = addNotesFromOldFile(to: notes) }
        } else if let data = try? Data(contentsOf: unsavedURL) {
            // Still waiting for the folder. Kept, so that text typed now is
            // added to it and does not replace it.
            stuck = (try? JSONDecoder().decode([NoteLibrary.UnsavedNote].self, from: data)) ?? []
            keptUnsaved = stuck
        }
        if isLocationLost { problem = .folderForgotten }
        if backingUp { writeBackup(of: notes) }
        return notes.isEmpty ? [Note()] : notes
    }

    private func open() -> [Note] {
        if let location = readLocation() {
            isLocationSaved = true
            knownOldTexts = location.oldTexts.map(Set.init)
            return openFolder(location.folder.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? defaultFolder)
        }
        isLocationSaved = false

        let old = loadNotesFile()
        knownOldTexts = Set(old.map(Self.textHash))

        if NoteLibrary.hasIndex(in: defaultFolder) {
            // The folder is there but not on record: Jot stopped right after
            // moving, or the record was lost. Anything only in the old file is
            // brought along; an extra note is better than a missing one.
            let notes = openFolder(defaultFolder)
            guard isOpen, let library else { return notes }
            let ids = Set(notes.map(\.id)), texts = Set(notes.map(\.text))
            let missing = old.filter { !$0.isBlank && !ids.contains($0.id) && !texts.contains($0.text) }
                .map { $0.yielding(to: notes) }
            guard !missing.isEmpty else {
                noteLocation(defaultFolder)
                return notes
            }
            let outcome = library.save(missing + notes)
            if outcome.saved { noteLocation(defaultFolder) }
            return outcome.notes ?? missing + notes
        }

        if old.contains(where: { !$0.isBlank }) { return migrate(old) }

        // Nothing to move. The folder is made when there is something to save.
        let library = NoteLibrary(folder: defaultFolder, createsFolder: true)
        use(library)
        isOpen = true
        guard FileManager.default.fileExists(atPath: defaultFolder.path) else { return [] }
        let outcome = library.load()
        isOpen = outcome.isAvailable
        report(outcome)
        return outcome.notes ?? []
    }

    private func openFolder(_ folder: URL, trusted: Bool = false) -> [Note] {
        let isDefault = folder.standardizedFileURL.path == defaultFolder.standardizedFileURL.path
        let library = NoteLibrary(folder: folder, createsFolder: isDefault)
        use(library)
        isOpen = false

        let hasIndex = NoteLibrary.hasIndex(in: folder)
        let remembered = lastBackup()
        if !hasIndex, !trusted, remembered.contains(where: { !$0.isBlank }), NoteLibrary.markdownFiles(in: folder).isEmpty {
            // There were notes and now there is nothing, not even the index.
            guard isDefault else {
                // Most likely a disk that is not there. Its notes are not gone.
                problem = .folderUnavailable(folder.path)
                return []
            }
            // Same disk as this file, so it really was removed.
            let outcome = library.save(remembered)
            isOpen = outcome.isAvailable
            report(outcome)
            if outcome.saved { problem = .folderRebuilt }
            return outcome.notes ?? remembered
        }
        let outcome = library.load(remembering: remembered)
        if hasIndex, remembered.contains(where: { outcome.missing.contains($0.id) }) { keepLastBackup() }
        if !outcome.isAvailable, isDefault, remembered.isEmpty {
            isOpen = true
            return []
        }
        isOpen = outcome.isAvailable
        report(outcome)
        return outcome.notes ?? []
    }

    private static func textHash(_ note: Note) -> String { NoteLibrary.hash(Data(note.text.utf8)) }

    /// Adds what an older Jot wrote after the move: an old copy opened from
    /// Downloads, or a Mac put back to an earlier day. Only ever adds, and at
    /// the end, where Jot opens. A note changed there comes in beside the one
    /// here, since either may be the one to keep.
    private func addNotesFromOldFile(to notes: [Note]) -> [Note] {
        guard let library, !isLocationLost,
              let data = try? Data(contentsOf: fileURL), let old = Self.decodeNotes(data)
        else { return notes }
        let known = knownOldTexts
        let unseen = old.filter { known?.contains(Self.textHash($0)) != true }
        guard !unseen.isEmpty else { return notes }

        var ids = Set(notes.map(\.id)), texts = Set(notes.map(\.text))
        var added: [Note] = []
        // Without a record there is no telling new from deleted here since.
        for note in unseen where known != nil && !note.isBlank && texts.insert(note.text).inserted {
            added.append(ids.insert(note.id).inserted ? note : note.duplicate())
        }
        var result = notes
        if !added.isEmpty {
            copyImages(of: added, to: library.folder)
            let outcome = library.save(notes + added)
            finish(outcome)
            result = outcome.notes ?? notes + added
            // Tried again at the next launch.
            guard outcome.saved else { return result }
            if problem == nil { problem = .addedFromOldFile(added.count) }
        }
        // Never forgets one: the file can be away for a while and come back.
        knownOldTexts = (known ?? []).union(unseen.map(Self.textHash))
        noteLocation(library.folder)
        return result
    }

    /// An image that cannot be copied is no reason to leave the text behind.
    private func copyImages(of notes: [Note], to folder: URL) {
        let source = fileURL.deletingLastPathComponent().appendingPathComponent(Attachments.directoryName)
        let target = folder.appendingPathComponent(Attachments.directoryName, isDirectory: true)
        for name in (try? FileManager.default.contentsOfDirectory(atPath: source.path)) ?? []
        where notes.contains(where: { $0.text.contains("(\(Attachments.directoryName)/\(name))") }) {
            let to = target.appendingPathComponent(name)
            guard !FileManager.default.fileExists(atPath: to.path) else { continue }
            do {
                try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
                try FileManager.default.copyItem(at: source.appendingPathComponent(name), to: to)
            } catch {
                NSLog("Jot: could not copy \(name): \(error)")
            }
        }
    }

    /// Nil for anything that is not a list with notes in it.
    private static func decodeNotes(_ data: Data) -> [Note]? {
        // Current format: objects carrying an id.
        if let notes = try? JSONDecoder().decode([Note].self, from: data), !notes.isEmpty { return notes }
        // Files written before notes had identities are a bare string array.
        if let legacy = try? JSONDecoder().decode([String].self, from: data), !legacy.isEmpty {
            return legacy.map { Note(text: $0) }
        }
        return nil
    }

    /// What 1.7 and earlier wrote, in any of the shapes they wrote it.
    private func loadNotesFile() -> [Note] {
        if let data = try? Data(contentsOf: fileURL) {
            if let notes = Self.decodeNotes(data) { return notes }
            // Neither shape decoded. An empty file is just an empty file, but
            // bytes we cannot read are somebody's notes in a damaged state.
            // Move them out of the way of whatever is saved next.
            if !data.isEmpty { moveAside(fileURL) }
        }
        if allowsLegacyMigration, let migrated = migrateFromUserDefaults() {
            writeNotesFile(migrated)
            return migrated
        }
        return []
    }

    // MARK: - Moving out of notes.json

    enum MoveError: LocalizedError, Equatable {
        case notReady
        case notSaved
        case sameFolder
        case insideNotesFolder
        case notAFolder
        case differs(String)
        case imageClash(String)
        case notRecorded

        var errorDescription: String? {
            switch self {
            case .notReady: return "Jot can't reach the current notes folder, so there is nothing to move yet."
            case .notSaved: return "Some notes couldn't be saved first, so nothing was moved."
            case .sameFolder: return "Your notes are already in that folder."
            case .insideNotesFolder: return "That folder is inside the notes folder. Choose one outside it."
            case .notAFolder: return "Jot couldn't open that folder."
            case .differs(let name): return "“\(name)” didn't read back the same after copying."
            case .imageClash(let name): return "That folder already has a different image called “\(name)”."
            case .notRecorded: return "Jot couldn't record the new folder."
            }
        }
    }

    /// Writes the old notes into a new folder, reads them back, and switches
    /// only if every one is the same. Built out of sight and then renamed, so
    /// stopping halfway leaves nothing that could be taken for the real thing.
    private func migrate(_ old: [Note]) -> [Note] {
        let destination = defaultFolder
        let attachments = fileURL.deletingLastPathComponent().appendingPathComponent(Attachments.directoryName)
        let fileManager = FileManager.default
        let before = (try? fileManager.contentsOfDirectory(atPath: destination.path)) ?? []
        var placed: [Note] = []
        do {
            let isEmpty = before.isEmpty
            let notes: [Note]
            if isEmpty {
                let staging = destination.deletingLastPathComponent()
                    .appendingPathComponent(".Notes-moving", isDirectory: true)
                // Only ever holds copies of what is still in the old file.
                try? fileManager.removeItem(at: staging)
                try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
                defer { try? fileManager.removeItem(at: staging) }
                notes = try fill(staging, with: old, attachments: attachments, coordinates: false)
                guard rename(staging.path, destination.path) == 0 else {
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                }
            } else {
                notes = try fill(destination, with: old, attachments: attachments)
            }
            placed = notes
            let library = NoteLibrary(folder: destination, createsFolder: true)
            let outcome = library.load()
            try verify(outcome.notes ?? [], against: notes)
            noteLocation(destination)
            use(library)
            isOpen = true
            NSLog("Jot: moved \(notes.count) note(s) into \(destination.path)")
            return notes
        } catch {
            NSLog("Jot: notes stay in \(fileURL.path): \(error)")
            if !placed.isEmpty { takeBack(placed, from: destination, keeping: Set(before)) }
            mode = .notesFile
            library = nil
            Self.active = nil
            problem = .migrationFailed(error.localizedDescription)
            return old
        }
    }

    /// Undoes a move that did not check out. The index goes first: with it
    /// there, the next launch would open these copies in place of `notes.json`
    /// and whatever was typed since. Files with any other text are not Jot's.
    private func takeBack(_ notes: [Note], from folder: URL, keeping others: Set<String>) {
        let fileManager = FileManager.default
        let privateDirectory = folder.appendingPathComponent(NoteLibrary.privateDirectoryName)
        let index = privateDirectory.appendingPathComponent(NoteLibrary.indexName)
        if unlink(index.path) != 0 { NSLog("Jot: could not remove \(index.path): \(String(cString: strerror(errno)))") }
        rmdir(privateDirectory.path)
        let texts = Set(notes.map { Data($0.text.utf8) })
        for name in NoteLibrary.markdownFiles(in: folder) where !others.contains(name) {
            let file = folder.appendingPathComponent(name)
            if let data = try? Data(contentsOf: file), texts.contains(data) { try? fileManager.removeItem(at: file) }
        }
        // `rmdir` only takes a folder with nothing left in it.
        rmdir(folder.path)
    }

    /// Writes `notes` into `folder`, beside whatever is there already, and
    /// checks every file and image before writing the index. Nothing that was
    /// in the folder is lost: a different version of the same note is kept as
    /// a conflict copy. On failure the files it added are taken away again.
    private func fill(
        _ folder: URL, with notes: [Note], names: [UUID: String] = [:], attachments: URL, coordinates: Bool = true
    ) throws -> [Note] {
        let library = NoteLibrary(folder: folder, createsFolder: false, coordinates: coordinates)
        let loaded = library.load()
        guard loaded.isAvailable else { throw MoveError.notAFolder }
        let already = library.fileNames
        var list: [Note] = []
        var ids = Set<UUID>()
        for note in notes where !note.isBlank {
            // Two notes under one id would share a file.
            let isTwin = !ids.insert(note.id).inserted
            list.append(isTwin ? note.duplicate().yielding(to: list) : note)
        }
        let mine = Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0.text) })
        for other in loaded.notes ?? [] {
            if mine[other.id] == nil {
                list.append(other.yielding(to: list))
            } else if mine[other.id] != other.text {
                guard let copy = library.addConflictCopy(of: other) else { throw MoveError.differs(other.menuTitle) }
                list.append(copy)
            }
        }

        library.preferredNames = names
        var added: [URL] = []
        do {
            let outcome = library.save(list, writesIndex: false)
            added = library.fileNames.filter { mine[$0.key] != nil && already[$0.key] == nil }.map { library.url($0.value) }
            guard outcome.saved else { throw MoveError.differs(outcome.unsaved.first?.note.menuTitle ?? folder.path) }
            added += try copyAttachments(from: attachments, to: folder)
            willVerify?(folder)
            let files = library.fileNames
            for note in list {
                guard let name = files[note.id],
                      (try? Data(contentsOf: library.url(name))) == Data(note.text.utf8)
                        || mine[note.id] == nil
                else { throw MoveError.differs(note.menuTitle) }
            }
            guard library.markAsLibrary(list) else { throw MoveError.notRecorded }
        } catch {
            for url in added { try? FileManager.default.removeItem(at: url) }
            throw error
        }
        return list
    }

    private func verify(_ found: [Note], against expected: [Note]) throws {
        for (at, note) in expected.enumerated() where at >= found.count || found[at] != note {
            throw MoveError.differs(note.menuTitle)
        }
        guard found.count == expected.count else { throw MoveError.differs(found[expected.count].menuTitle) }
    }

    /// Copies, never moves: 1.7 still looks for its images where they were.
    private func copyAttachments(from source: URL, to folder: URL) throws -> [URL] {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: source.path) else { return [] }
        let target = folder.appendingPathComponent(Attachments.directoryName, isDirectory: true)
        var added: [URL] = []
        do {
            for name in try fileManager.contentsOfDirectory(atPath: source.path) where !name.hasPrefix(".") {
                let from = source.appendingPathComponent(name), to = target.appendingPathComponent(name)
                if !fileManager.fileExists(atPath: to.path) {
                    try fileManager.createDirectory(at: target, withIntermediateDirectories: true)
                    try fileManager.copyItem(at: from, to: to)
                    added.append(to)
                }
                guard fileManager.contentsEqual(atPath: from.path, andPath: to.path) else {
                    throw MoveError.imageClash(name)
                }
            }
        } catch {
            for url in added { try? fileManager.removeItem(at: url) }
            throw error
        }
        return added
    }

    /// Copies the notes and images to `destination`, checks the copy, and uses
    /// it from then on. The old folder is left as it is. Notes already in
    /// `destination` join the list. Throws, and changes nothing, if the copy
    /// is not the same.
    ///
    /// The old folder stays locked until the new one is on record. A note the
    /// command-line tool added to it in between would be left behind.
    func moveNotesFolder(to destination: URL, notes: [Note]) throws -> [Note] {
        guard mode == .folder, isOpen, let library else { throw MoveError.notReady }
        return try NoteLibrary.exclusively(library.folder) { _ in
            try move(library, to: destination, notes: notes)
        }
    }

    private func move(_ library: NoteLibrary, to destination: URL, notes: [Note]) throws -> [Note] {
        let from = library.folder.resolvingSymlinksInPath().path
        let to = destination.resolvingSymlinksInPath().path
        guard from != to else { throw MoveError.sameFolder }
        guard !to.hasPrefix(from + "/") else { throw MoveError.insideNotesFolder }
        let outcome = persist(notes)
        guard outcome.saved else { throw MoveError.notSaved }

        let isDefault = to == defaultFolder.resolvingSymlinksInPath().path
        if isDefault {
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        }
        // A note made this session in a folder nobody has saved to yet.
        let source = library.folder
        let moved = try fill(
            destination, with: outcome.notes ?? notes, names: library.fileNames,
            attachments: source.appendingPathComponent(Attachments.directoryName))
        copyUnreadableFiles(from: source, to: destination)

        let new = NoteLibrary(folder: destination, createsFolder: isDefault)
        let reread = new.load()
        try verify(reread.notes ?? [], against: moved)
        guard saveLocation(destination) else { throw MoveError.notRecorded }
        use(new)
        isOpen = true
        problem = nil
        report(reread)
        return moved.isEmpty ? [Note()] : moved
    }

    /// Files Jot cannot read still belong with the notes.
    private func copyUnreadableFiles(from source: URL, to destination: URL) {
        for name in unreadable {
            try? FileManager.default.copyItem(
                at: source.appendingPathComponent(name), to: destination.appendingPathComponent(name))
        }
    }

    /// Uses a folder of notes as it is, without copying anything into it. For
    /// when the folder has been moved in Finder, or its disk has another name.
    /// Text that could not be saved to the old one is added.
    func useNotesFolder(at folder: URL, notes: [Note]) throws -> [Note] {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw MoveError.notAFolder
        }
        guard mode != .notesFile else { throw MoveError.notReady }
        _ = persist(notes)
        let before = (library, isOpen, problem)
        problem = nil
        var loaded = openFolder(folder, trusted: true)
        guard isOpen, let library, library.markAsLibrary(loaded), saveLocation(folder) else {
            if let old = before.0 { use(old) }
            (isOpen, problem) = (before.1, before.2)
            throw MoveError.notAFolder
        }
        loaded = replayUnsaved(into: loaded)
        return loaded.isEmpty ? [Note()] : loaded
    }

    // MARK: - Saving

    /// Writes what has changed. The outcome can hold a new list, when a file
    /// turns out to have been changed elsewhere, and the caller must take it.
    func persist(_ notes: [Note], deleting: Set<UUID> = [], editing: Set<UUID> = []) -> NoteLibrary.Outcome {
        if mode == .unopened { _ = load(backingUp: false) }
        guard mode == .folder, let library else {
            var outcome = NoteLibrary.Outcome()
            outcome.isAvailable = writeNotesFile(notes)
            return outcome
        }
        guard isOpen else { return check(notes, editing: editing) }
        let outcome = library.save(notes, deleting: deleting, editing: editing)
        finish(outcome)
        return outcome
    }

    /// `persist` for callers that hold no list to update.
    @discardableResult
    func save(_ notes: [Note]) -> Bool {
        persist(notes).saved
    }

    /// Looks for changes made outside Jot. Cheap when there are none: names
    /// and dates are compared, and only files that differ are read.
    func check(_ notes: [Note], editing: Set<UUID> = []) -> NoteLibrary.Outcome {
        guard mode == .folder, let library else { return NoteLibrary.Outcome() }
        guard isOpen else {
            // Nothing has been read since launch. What was typed meanwhile
            // goes through the unsaved file, the same as after a relaunch.
            let typed = notes.filter { !$0.isBlank }.map { NoteLibrary.UnsavedNote(note: $0, baseHash: nil) }
            keepUnsaved(typed)
            var outcome = NoteLibrary.Outcome()
            let loaded = openFolder(library.folder)
            guard isOpen else {
                outcome.isAvailable = false
                outcome.unsaved = typed
                return outcome
            }
            outcome.notes = replayUnsaved(into: loaded)
            writeBackup(of: outcome.notes ?? [])
            return outcome
        }
        var outcome = library.check(notes)
        backUpRemoved(outcome.removed, from: notes)
        if outcome.isAvailable, !outcome.unsaved.isEmpty {
            // Text the folder does not have, now that the folder is there.
            let saved = library.save(outcome.notes ?? notes, editing: editing)
            outcome.notes = saved.notes ?? outcome.notes
            outcome.updated.formUnion(saved.updated)
            outcome.conflicts.merge(saved.conflicts) { first, _ in first }
            outcome.unsaved = saved.unsaved
            outcome.isAvailable = saved.isAvailable
            outcome.needsRecheck = outcome.needsRecheck || saved.needsRecheck
        }
        finish(outcome)
        return outcome
    }

    /// The note's file, given the name its title asks for. Returns the name.
    func renameFileToMatchTitle(of note: Note, in notes: [Note]) -> String? {
        guard mode == .folder, isOpen else { return nil }
        return library?.renameToMatchTitle(note, in: notes)
    }

    /// The file a note is in, nil while it has none.
    func fileURL(of id: UUID) -> URL? {
        guard mode == .folder, let library else { return nil }
        return library.fileNames[id].map(library.url)
    }

    private func finish(_ outcome: NoteLibrary.Outcome) {
        keepUnsaved(outcome.unsaved)
        if !isLocationSaved, outcome.saved, let library, !library.fileNames.isEmpty {
            noteLocation(library.folder)
        }
        report(outcome)
    }

    private func report(_ outcome: NoteLibrary.Outcome) {
        if outcome.looked { (unreadable, downloading) = (outcome.unreadable, outcome.downloading) }
        if !outcome.isAvailable {
            problem = .folderUnavailable(library?.folder.path ?? "")
        } else if !outcome.unsaved.isEmpty {
            problem = .notSaved(outcome.unsaved.map(\.note.menuTitle))
        } else if !outcome.conflicts.isEmpty {
            problem = .conflict(outcome.conflicts.count)
        } else if !unreadable.isEmpty {
            problem = .unreadable(unreadable)
        } else if !outcome.downloading.isEmpty {
            problem = .downloading(outcome.downloading.count)
        } else {
            problem = isLocationLost ? .folderForgotten : nil
        }
    }

    // MARK: - Text that could not be written

    /// Beside `notes.json`, which is on the startup disk even when the notes
    /// folder is not. Quitting with a folder missing must not cost the text.
    private var unsavedURL: URL { fileURL.deletingLastPathComponent().appendingPathComponent("unsaved-notes.json") }
    private var keptUnsaved: [NoteLibrary.UnsavedNote] = []
    /// Read from that file and still not in the folder.
    private var stuck: [NoteLibrary.UnsavedNote] = []

    private func keepUnsaved(_ unsaved: [NoteLibrary.UnsavedNote]) {
        let mine = unsaved + stuck
        guard mine != keptUnsaved else { return }
        // The app and the command-line tool share this file. What the other
        // one left in it is still waiting to be replayed.
        let there = (try? JSONDecoder().decode([NoteLibrary.UnsavedNote].self, from: Data(contentsOf: unsavedURL))) ?? []
        let all = mine + there.filter { !keptUnsaved.contains($0) && !mine.contains($0) }
        if all.isEmpty {
            try? FileManager.default.removeItem(at: unsavedURL)
            keptUnsaved = []
            return
        }
        do {
            try JSONEncoder().encode(all).write(to: unsavedURL, options: .atomic)
            keptUnsaved = mine
        } catch {
            NSLog("Jot: could not keep unsaved notes: \(error)")
        }
    }

    /// Puts back what an earlier run could not save. If the file has changed
    /// since, both versions are kept.
    private func replayUnsaved(into loaded: [Note]) -> [Note] {
        guard let library, let data = try? Data(contentsOf: unsavedURL) else { return loaded }
        guard let unsaved = try? JSONDecoder().decode([NoteLibrary.UnsavedNote].self, from: data) else {
            moveAside(unsavedURL)
            return loaded
        }
        keptUnsaved = unsaved
        stuck = []
        var notes = loaded
        var replayed = Set<UUID>()
        for item in unsaved {
            // The app and the tool can each have left a version of one note.
            let isFirst = replayed.insert(item.note.id).inserted
            guard let at = notes.firstIndex(where: { $0.id == item.note.id }) else {
                if !notes.contains(where: { $0.text == item.note.text }) { notes.append(item.note.yielding(to: notes)) }
                continue
            }
            if notes[at].text == item.note.text { continue }
            if isFirst, library.hash(of: item.note.id) == item.baseHash {
                notes[at].text = item.note.text
            } else if let copy = library.addConflictCopy(of: item.note) {
                notes.insert(copy, at: at + 1)
            } else {
                stuck.append(item)
            }
        }
        let outcome = library.save(notes)
        finish(outcome)
        return outcome.notes ?? notes
    }

    /// Renames a file that would not decode to `<name>.unreadable-<stamp>.json`
    /// beside it, so nothing the app does afterwards can destroy it.
    ///
    /// There is no recovery UI: the point is only that the failure stops being
    /// destructive and leaves something a person can find. The dated `Backups/`
    /// copies are still the first thing to reach for; this is the damaged
    /// original itself, which those backups do not contain.
    private func moveAside(_ url: URL) {
        let directory = url.deletingLastPathComponent()
        let name = url.deletingPathExtension().lastPathComponent
        let stamp = Self.timestampFormatter.string(from: Date())
        var destination = directory.appendingPathComponent("\(name).unreadable-\(stamp).json")

        // Two bad loads inside the same second would otherwise land on the
        // same name, and the second must not overwrite the first.
        if FileManager.default.fileExists(atPath: destination.path) {
            let suffix = UUID().uuidString.prefix(8)
            destination = directory.appendingPathComponent("\(name).unreadable-\(stamp)-\(suffix).json")
        }

        do {
            try FileManager.default.moveItem(at: url, to: destination)
            NSLog("Jot: \(url.path) did not decode; kept the original at \(destination.path)")
        } catch {
            NSLog("Jot: \(url.path) did not decode and could not be moved aside: \(error)")
        }
    }

    /// Writes `notes.json`, atomically. Only for as long as notes live there.
    @discardableResult
    private func writeNotesFile(_ notes: [Note]) -> Bool {
        let notes = notes.isEmpty ? [Note()] : notes
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let data = try JSONEncoder().encode(notes)
            try data.write(to: fileURL, options: .atomic)
            return true
        } catch {
            NSLog("Jot: failed to save notes to \(fileURL.path): \(error)")
            return false
        }
    }

    // MARK: - Backups

    /// Where Recently Deleted lives: beside the notes file, so whatever
    /// redirects the notes (a test's temp file, `JOT_NOTES_FILE`) redirects
    /// the trash with it. A test store can never write into the real trash.
    var trashFileURL: URL {
        fileURL.deletingLastPathComponent().appendingPathComponent("trash.json")
    }

    var backupFileURL: URL {
        backupDirectoryURL.appendingPathComponent("notes.backup.json")
    }

    var backupDirectoryURL: URL {
        fileURL.deletingLastPathComponent().appendingPathComponent("Backups", isDirectory: true)
    }

    /// How many dated copies to keep beside the newest one.
    static let backupsKept = 10

    /// Keeps the last known-good contents beside the live file.
    ///
    /// A scratchpad's whole value is that the text is still there. One note was
    /// lost to a clobbered save during development, which is one more than this
    /// should ever cost — a copy per launch is cheap insurance against the next
    /// bug doing the same thing silently.
    ///
    /// Still one JSON file holding every note, as 1.7 wrote it, so each version
    /// can restore the other's.
    ///
    /// Two launches in one second share a dated copy, unless `always`.
    private func writeBackup(of notes: [Note], always: Bool = false) {
        // Never let a backup of nothing overwrite a backup of something.
        guard notes.contains(where: { !$0.isBlank }), let data = try? JSONEncoder().encode(notes) else { return }

        try? FileManager.default.createDirectory(at: backupDirectoryURL, withIntermediateDirectories: true)
        try? data.write(to: backupFileURL, options: .atomic)

        // A single backup is only one mistake deep: overwrite the live file
        // twice and the good copy is gone too. Dated copies mean a bad state
        // has to survive ten launches before it costs anything.
        let stamp = Self.timestampFormatter.string(from: Date())
        let dated = always ? unusedBackupURL(from: Date())
            : backupDirectoryURL.appendingPathComponent("notes-\(stamp).json")
        if !FileManager.default.fileExists(atPath: dated.path) {
            try? data.write(to: dated, options: .atomic)
        }
        pruneBackups()
    }

    /// Brings the undated copy up to date when Jot quits, without using up one
    /// of the dated ones. It is what the next launch goes by if the folder or
    /// its index has been lost, and it holds text no launch has seen.
    func refreshBackup(of notes: [Note]) {
        guard mode == .notesFile || isOpen, notes.contains(where: { !$0.isBlank }),
              let data = try? JSONEncoder().encode(notes)
        else { return }
        try? FileManager.default.createDirectory(at: backupDirectoryURL, withIntermediateDirectories: true)
        try? data.write(to: backupFileURL, options: .atomic)
    }

    /// Notes are gone from the folder that the undated copy still has, and it
    /// is about to be replaced. Gives it a date, so it can be restored.
    private func keepLastBackup() {
        let written = (try? FileManager.default.attributesOfItem(atPath: backupFileURL.path))?[.modificationDate] as? Date
        try? FileManager.default.copyItem(at: backupFileURL, to: unusedBackupURL(from: written ?? Date()))
    }

    /// The name for a dated copy, a second or more later if that one is taken.
    private func unusedBackupURL(from date: Date) -> URL {
        var date = date
        while true {
            let url = backupDirectoryURL.appendingPathComponent("notes-\(Self.timestampFormatter.string(from: date)).json")
            guard FileManager.default.fileExists(atPath: url.path) else { return url }
            date += 1
        }
    }

    private func lastBackup() -> [Note] {
        (try? JSONDecoder().decode([Note].self, from: Data(contentsOf: backupFileURL))) ?? []
    }

    /// A note whose file was removed elsewhere leaves the list, and the backup
    /// is then the only copy. The one from launch may be older than the note.
    private func backUpRemoved(_ removed: [Note], from notes: [Note]) {
        guard !removed.isEmpty else { return }
        let kept = Set(lastBackup().map(\.text))
        guard removed.contains(where: { !kept.contains($0.text) }) else { return }
        writeBackup(of: notes, always: true)
    }

    // MARK: - Restoring

    /// One restorable copy in `Backups/`.
    struct Backup: Equatable {
        let url: URL
        let date: Date
        let noteCount: Int
        /// Taken just before an earlier restore, so that restore can be undone.
        let isPreRestore: Bool
    }

    /// Prefix for the copy of the live notes written just before a restore.
    /// Not `notes-`, so the ten-copy rotation never prunes the one thing that
    /// undoes a restore; they get their own, smaller rotation instead.
    static let preRestorePrefix = "prerestore-"
    static let preRestoreKept = 5

    /// Every readable dated backup, newest first. Unreadable files are
    /// skipped rather than offered, since restoring one could only fail.
    func backups() -> [Backup] {
        let files = (try? FileManager.default.contentsOfDirectory(at: backupDirectoryURL, includingPropertiesForKeys: nil)) ?? []
        var result: [Backup] = []
        for url in files where url.pathExtension == "json" {
            let name = url.deletingPathExtension().lastPathComponent
            let isPre = name.hasPrefix(Self.preRestorePrefix)
            guard isPre || name.hasPrefix("notes-") else { continue }
            let stamp = String(name.dropFirst(isPre ? Self.preRestorePrefix.count : "notes-".count))
            guard let date = Self.timestampFormatter.date(from: stamp),
                  let data = try? Data(contentsOf: url),
                  let notes = try? JSONDecoder().decode([Note].self, from: data)
            else { continue }
            result.append(Backup(url: url, date: date, noteCount: notes.filter { !$0.isBlank }.count, isPreRestore: isPre))
        }
        return result.sorted { $0.date > $1.date }
    }

    /// Reads `backup` and, before handing it back, keeps a copy of `current`
    /// so the restore itself can be undone from the same menu. Throws if the
    /// backup can't be read; nothing is written in that case.
    func restore(_ backup: Backup, replacing current: [Note], now: Date = Date()) throws -> [Note] {
        let notes = try JSONDecoder().decode([Note].self, from: Data(contentsOf: backup.url))
        guard !notes.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        if current.contains(where: { !$0.isBlank }) {
            try FileManager.default.createDirectory(at: backupDirectoryURL, withIntermediateDirectories: true)
            let stamp = Self.timestampFormatter.string(from: now)
            var target = backupDirectoryURL.appendingPathComponent("\(Self.preRestorePrefix)\(stamp).json")
            var n = 2
            while FileManager.default.fileExists(atPath: target.path) {
                target = backupDirectoryURL.appendingPathComponent("\(Self.preRestorePrefix)\(stamp)-\(n).json"); n += 1
            }
            try JSONEncoder().encode(current).write(to: target, options: .atomic)
            let pre = ((try? FileManager.default.contentsOfDirectory(at: backupDirectoryURL, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.lastPathComponent.hasPrefix(Self.preRestorePrefix) }
                .sorted { $0.lastPathComponent > $1.lastPathComponent }
            for stale in pre.dropFirst(Self.preRestoreKept) { try? FileManager.default.removeItem(at: stale) }
        }
        return notes
    }

    private func pruneBackups() {
        let fileManager = FileManager.default
        guard let all = try? fileManager.contentsOfDirectory(
            at: backupDirectoryURL,
            includingPropertiesForKeys: nil
        ) else { return }

        let dated = all
            .filter { $0.lastPathComponent.hasPrefix("notes-") }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }

        for stale in dated.dropFirst(Self.backupsKept) {
            try? fileManager.removeItem(at: stale)
        }
    }

    private static let timestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter
    }()

    /// One-time import of notes written by the pre-1.0 `UserDefaults` build.
    /// Returns nil when there is nothing to migrate.
    private func migrateFromUserDefaults() -> [Note]? {
        guard let defaults = UserDefaults(suiteName: Self.legacyDomain),
              let legacy = defaults.stringArray(forKey: Self.legacyKey)
        else { return nil }

        let salvaged = legacy.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !salvaged.isEmpty else { return nil }

        NSLog("Jot: migrated \(salvaged.count) note(s) from \(Self.legacyDomain)")
        return salvaged.map { Note(text: $0) }
    }
}

/// Something about storage worth telling the user, in words for a banner.
enum StorageProblem: Equatable {
    case migrationFailed(String)
    case folderUnavailable(String)
    case folderForgotten
    case folderRebuilt
    case notSaved([String])
    case conflict(Int)
    case addedFromOldFile(Int)
    case unreadable([String])
    case downloading(Int)

    /// Whether choosing the folder again would help.
    var isAboutFolder: Bool {
        switch self {
        case .folderUnavailable, .folderForgotten: return true
        default: return false
        }
    }

    /// True while it lasts, as opposed to something that has happened. The
    /// first kind goes away by itself.
    var isOngoing: Bool {
        switch self {
        case .folderUnavailable, .folderForgotten, .notSaved, .unreadable, .downloading: return true
        case .migrationFailed, .folderRebuilt, .conflict, .addedFromOldFile: return false
        }
    }

    var message: String {
        switch self {
        case .migrationFailed(let reason):
            return "Jot couldn't move your notes into a folder, so they stay where they were. \(reason)"
        case .folderUnavailable(let path):
            return "Jot can't open the notes folder at \(path). Your notes are still there. Anything you write now is kept and added when the folder is back."
        case .folderForgotten:
            return "Jot lost track of which folder your notes are in. If you had moved it, choose the folder again in Settings."
        case .folderRebuilt:
            return "The notes folder was missing, so Jot made a new one from the last backup."
        case .notSaved(let titles):
            return titles.count == 1
                ? "“\(titles[0])” couldn't be saved to the notes folder. Jot has kept it and will try again."
                : "\(titles.count) notes couldn't be saved to the notes folder. Jot has kept them and will try again."
        case .conflict(let count):
            return count == 1
                ? "This note was also changed outside Jot. Both versions were kept."
                : "\(count) notes were also changed outside Jot. Both versions were kept."
        case .addedFromOldFile(let count):
            return count == 1
                ? "Jot found a note written in an older version of Jot and added it after your other notes."
                : "Jot found \(count) notes written in an older version of Jot and added them after your other notes."
        case .unreadable(let names):
            return names.count == 1
                ? "Jot can't read “\(names[0])” and has left it alone."
                : "Jot can't read \(names.count) files in the notes folder and has left them alone."
        case .downloading(let count):
            return count == 1 ? "1 note is still downloading from iCloud." : "\(count) notes are still downloading from iCloud."
        }
    }
}
