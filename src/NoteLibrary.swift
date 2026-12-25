import CryptoKit
import Foundation

/// A folder of notes: one Markdown file each, and `.jot/index.json` for what a
/// text file cannot say (order, fonts, card heights, pins).
///
/// The files are the notes. The index only describes them, so losing it costs
/// order and fonts and never a word, and nothing here deletes a file because
/// the index does not mention it. Where the two sides disagree and one has to
/// give way, the text that loses is kept as a file of its own.
///
/// Free of AppKit: the command-line tool compiles this same file. Not
/// thread-safe; each instance belongs to one thread. Two processes (the app
/// and the tool) may use one folder at once, see `withLock`.
final class NoteLibrary {
    static let indexVersion = 1
    static let privateDirectoryName = ".jot"
    static let indexName = "index.json"

    /// How long a file has to be gone before its note is dropped. Some editors
    /// and git save by deleting a file and writing it again, and a look taken
    /// between the two must not close the note.
    static let missingGrace: TimeInterval = 1.5

    let folder: URL
    /// Whether a missing folder is made again. True only for Jot's own folder
    /// in Application Support. A folder the user picked can be on a disk that
    /// is not plugged in, and making it would put a second, empty one on the
    /// startup disk under the same path.
    let createsFolder: Bool
    private let coordinates: Bool

    init(folder: URL, createsFolder: Bool, coordinates: Bool = true) {
        self.folder = folder
        self.createsFolder = createsFolder
        self.coordinates = coordinates
    }

    // MARK: - What callers get back

    /// A note whose text is not in its file, and the file it started from.
    struct UnsavedNote: Codable, Equatable {
        var note: Note
        /// Hash of the file this text was edited from, nil for a new note.
        /// Says later whether the file has moved on in the meantime.
        var baseHash: String?
    }

    struct Outcome {
        /// The list to show from now on, or nil when nothing changed outside
        /// Jot. Whoever holds the list must take this one: the next save
        /// compares against it.
        var notes: [Note]?
        /// Notes whose text came in from disk.
        var updated: Set<UUID> = []
        /// Notes whose file is gone.
        var removed: [Note] = []
        /// Notes the index lists that had no file when the folder was opened.
        var missing: Set<UUID> = []
        /// Original note → the new note holding what Jot had, for each file
        /// changed on both sides.
        var conflicts: [UUID: UUID] = [:]
        /// Text that could not be written. Still only in memory.
        var unsaved: [UnsavedNote] = []
        /// Files that are not UTF-8 or may not be read. Left alone.
        var unreadable: [String] = []
        /// Files iCloud has not downloaded yet.
        var downloading: [String] = []
        var isAvailable = true
        /// Something is unsettled; look again in a moment.
        var needsRecheck = false
        /// Whether the folder was gone through, so that `unreadable` and
        /// `downloading` say something. A save that finds nothing moved is not.
        fileprivate(set) var looked = false
        fileprivate var indexSaved = true

        var saved: Bool { isAvailable && unsaved.isEmpty && indexSaved }
    }

    // MARK: - Index

    private struct Index: Codable, Equatable {
        struct Item: Codable, Equatable {
            var id: UUID
            var file: String
            var hash: String
            var fontName: String?
            var fontSize: Double?
            var cardHeight: Double?
            var pin: Int?
            var context: NoteContext?
            var daily: String?
        }
        var version: Int
        var notes: [Item]
    }

    /// Everything about a note that is not its text.
    private struct Details: Equatable {
        var fontName: String?
        var fontSize: Double?
        var cardHeight: Double?
        var pin: Int?
        var context: NoteContext?
        var daily: String?

        init() {}

        init(_ note: Note) {
            fontName = note.fontName
            fontSize = note.fontSize
            cardHeight = note.cardHeight
            pin = note.pin
            context = note.context
            daily = note.daily
        }

        init(_ item: Index.Item) {
            fontName = item.fontName
            fontSize = item.fontSize
            cardHeight = item.cardHeight
            pin = item.pin
            context = item.context
            daily = item.daily
        }

        func note(id: UUID, text: String) -> Note {
            Note(id: id, text: text, fontName: fontName, fontSize: fontSize, cardHeight: cardHeight,
                 pin: pin, context: context, daily: daily)
        }
    }

    /// Enough of a file's metadata to tell that it is still the one last read
    /// or written, without reading it.
    private struct Stamp: Equatable {
        var seconds: Int
        var nanoseconds: Int
        var size: Int64
        var inode: UInt64
    }

    private struct FileInfo {
        var stamp: Stamp
        /// Known to the file system, contents still in iCloud. Reading it
        /// would block until the download finishes.
        var isDownloaded: Bool
    }

    /// One note as the folder last had it.
    private struct Entry {
        var file: String
        var hash: String
        /// The text last read from or written to the file. Nil when the file
        /// is there but could not be read; such an entry has no note, and is
        /// kept only so that its place in the index survives.
        var text: String?
        var details: Details
        /// Nil when there should be no file (the note is blank just now).
        var stamp: Stamp?
        var missingSince: Date?
    }

    private var entries: [UUID: Entry] = [:]
    /// The order last read or written, including notes that could not be read.
    private var order: [UUID] = []
    private var writtenIndex: Index?
    private var indexStamp: Stamp?
    /// Notes whose file name still follows their title.
    private var unnamed: Set<UUID> = []
    /// Notes that left the list this session. Undoing a delete, or a file that
    /// comes back after a git checkout, gets its old name and identity.
    private var departed: [UUID: (entry: Entry, position: Int)] = [:]
    /// Every name in use, lowercased, while a save is under way. Listing the
    /// folder again for each new note made a migration quadratic.
    private var taken: Set<String> = []
    /// Names wanted for notes this folder has not seen, used by a move.
    var preferredNames: [UUID: String] = [:]

    /// Hash of the text the note's file had when last read or written.
    func hash(of id: UUID) -> String? { entries[id]?.stamp == nil ? nil : entries[id]?.hash }

    /// The file each note is in. Blank notes have none.
    var fileNames: [UUID: String] { entries.compactMapValues { $0.stamp == nil ? nil : $0.file } }

    private var privateDirectory: URL {
        folder.appendingPathComponent(Self.privateDirectoryName, isDirectory: true)
    }
    private var indexURL: URL { privateDirectory.appendingPathComponent(Self.indexName) }

    static func hasIndex(in folder: URL) -> Bool {
        FileManager.default.fileExists(
            atPath: folder.appendingPathComponent("\(privateDirectoryName)/\(indexName)").path)
    }

    static func markdownFiles(in folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter(isNoteFile)
    }

    private static func isNoteFile(_ name: String) -> Bool {
        !name.hasPrefix(".") && (name as NSString).pathExtension.lowercased() == NoteExporter.fileExtension
    }

    static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Loading

    /// Reads the whole folder. Changes nothing in it, apart from moving a
    /// damaged index aside and clearing out temporary files from a crash.
    ///
    /// `remembered` is what a backup knows. When the index is lost, a file
    /// whose text matches one of those notes gets its id, place and font back.
    func load(remembering remembered: @autoclosure () -> [Note] = []) -> Outcome {
        withLock {
            entries = [:]
            order = []
            departed = [:]
            unnamed = []
            var outcome = Outcome()
            outcome.notes = []
            guard folderExists(), !isIndexInCloud() else {
                // Without its index the folder would open in the wrong order,
                // and the next save would send that order to every other Mac.
                outcome.isAvailable = false
                return outcome
            }
            removeOldTemporaries()
            let index = readIndex()
            if let index {
                adoptIndex(index)
            } else {
                for note in remembered() where !note.isBlank && entries[note.id] == nil {
                    // No name, so it can only match a file by its text.
                    entries[note.id] = Entry(file: "", hash: Self.hash(Data(note.text.utf8)), text: nil,
                                             details: Details(note), stamp: nil)
                    order.append(note.id)
                }
            }
            do {
                return try reconcile([], deleting: [], now: Date(), isLoading: true, hadIndex: index != nil)
            } catch {
                outcome.isAvailable = false
                return outcome
            }
        }
    }

    private func adoptIndex(_ index: Index) {
        var names = Set<String>()
        for item in index.notes where entries[item.id] == nil && names.insert(item.file.lowercased()).inserted {
            entries[item.id] = Entry(file: item.file, hash: item.hash, text: nil, details: Details(item), stamp: nil)
            order.append(item.id)
        }
        writtenIndex = index
    }

    /// The index on disk, or nil when it is missing or damaged. A damaged one
    /// is moved aside, since the next save would write over it.
    private func readIndex() -> Index? {
        indexStamp = Self.info(at: indexURL)?.stamp
        guard indexStamp != nil else { return nil }
        if let data = try? Data(contentsOf: indexURL),
           var index = try? JSONDecoder().decode(Index.self, from: data) {
            // Notes are written to these names, and in a shared folder anyone
            // can edit them. One with a path in it leads out of the folder.
            index.notes.removeAll { !Self.isNoteFile($0.file) || $0.file.contains("/") }
            return index
        }
        let kept = privateDirectory.appendingPathComponent(
            "index.unreadable-\(Self.stampFormatter.string(from: Date()))-\(UUID().uuidString.prefix(4)).json")
        try? FileManager.default.moveItem(at: indexURL, to: kept)
        indexStamp = nil
        NSLog("Jot: the notes index did not decode; kept it at \(kept.path)")
        return nil
    }

    private func removeOldTemporaries() {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: privateDirectory.path)) ?? []
        where name.hasPrefix("tmp-") {
            let url = privateDirectory.appendingPathComponent(name)
            // Not a recent one, which another copy of Jot could be using.
            guard let stamp = Self.info(at: url)?.stamp,
                  Date().timeIntervalSince1970 - Double(stamp.seconds) > 86_400 else { continue }
            unlink(url.path)
        }
    }

    private func isIndexInCloud() -> Bool {
        guard Self.info(at: indexURL)?.isDownloaded == false else { return false }
        try? FileManager.default.startDownloadingUbiquitousItem(at: indexURL)
        return true
    }

    /// Whether iCloud still has to download a note here, or the index.
    /// `asking` starts the downloads.
    func isWaitingForCloud(asking: Bool) -> Bool {
        let missing = ((try? listFiles()) ?? [:]).filter { !$0.value.isDownloaded }.map { url($0.key) }
            + (Self.info(at: indexURL)?.isDownloaded == false ? [indexURL] : [])
        if asking { for file in missing { try? FileManager.default.startDownloadingUbiquitousItem(at: file) } }
        return !missing.isEmpty
    }

    // MARK: - Looking for outside changes

    /// Compares the folder with `notes`, the list as Jot has it now.
    func check(_ notes: [Note], now: Date = Date()) -> Outcome {
        withLock {
            var outcome: Outcome
            do {
                guard try prepareFolder() else { return unavailable(notes) }
                outcome = try reconcile(notes, deleting: [], now: now)
            } catch {
                return unavailable(notes)
            }
            if let list = outcome.notes { outcome.indexSaved = writeIndex(for: list) }
            outcome.unsaved = unsaved(in: outcome.notes ?? notes)
            return outcome
        }
    }

    private func unavailable(_ notes: [Note]) -> Outcome {
        var outcome = Outcome()
        outcome.isAvailable = false
        outcome.unsaved = unsaved(in: notes)
        return outcome
    }

    private func unsaved(in notes: [Note]) -> [UnsavedNote] {
        notes.compactMap { note in
            guard !note.isBlank else { return nil }
            let entry = entries[note.id]
            guard entry?.stamp == nil || entry?.text != note.text else { return nil }
            return UnsavedNote(note: note, baseHash: entry?.hash)
        }
    }

    private enum LibraryError: Error { case unavailable }

    /// Brings `entries` and the list up to date with the folder.
    ///
    /// Throws when the folder cannot be read, or is empty where it should not
    /// be: a disk that has gone away must never look like deleted notes.
    private func reconcile(
        _ notes: [Note], deleting: Set<UUID>, now: Date, isLoading: Bool = false, hadIndex: Bool = true
    ) throws -> Outcome {
        var outcome = Outcome()
        outcome.looked = true
        let files = try listFiles()
        let indexNow = Self.info(at: indexURL)?.stamp

        let expected = entries.values.contains { $0.stamp != nil }
        if !isLoading, files.isEmpty, indexNow == nil, expected {
            // Files and index gone together: an empty mount point, or the
            // folder was emptied. For Jot's own folder, write them all again.
            guard createsFolder else { throw LibraryError.unavailable }
            for id in entries.keys { entries[id]?.stamp = nil }
        }

        var list = notes
        var changed = false
        var position = Self.positions(in: list)

        // Another copy of Jot, or the command-line tool, has written the index.
        var fromDisk: [String: Index.Item] = [:]
        if indexNow == nil { indexStamp = nil }
        if !isLoading, indexNow != nil, indexNow != indexStamp, !isIndexInCloud(), let index = readIndex() {
            writtenIndex = index
            for item in index.notes {
                fromDisk[item.file.lowercased()] = item
                guard var entry = entries[item.id], let at = position[item.id] else { continue }
                // Take a detail from there only if it was not also changed here.
                let theirs = Details(item)
                if theirs != entry.details, Details(list[at]) == entry.details {
                    list[at] = theirs.note(id: item.id, text: list[at].text)
                    entry.details = theirs
                    entries[item.id] = entry
                    changed = true
                }
            }
        }

        // Same name first. Exactly, then ignoring case: a file renamed only in
        // case is the same file on most Macs, but two such files can sit side
        // by side on a case-sensitive disk.
        let looking = entries.filter { $0.value.stamp != nil || $0.value.text == nil }
        let ordered = Set(order)
        let everyID = order + entries.keys.filter { !ordered.contains($0) }
        var found: [UUID: String] = [:]
        for (id, entry) in looking where files[entry.file] != nil { found[id] = entry.file }
        let claimed = Set(found.values)
        var unclaimed = files.keys.filter { !claimed.contains($0) }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        for id in everyID where found[id] == nil {
            guard let name = looking[id]?.file.lowercased() else { continue }
            if let at = unclaimed.firstIndex(where: { $0.lowercased() == name }) {
                found[id] = unclaimed.remove(at: at)
            }
        }

        // Then the same text under another name: renamed elsewhere.
        var contents: [String: (data: Data, text: String)] = [:]
        let read: (String) -> (data: Data, text: String)? = { [self] name in
            if let known = contents[name] { return known }
            guard let info = files[name], info.isDownloaded,
                  let data = readFile(name, coordinated: !isLoading || files.count < 50)
            else { return nil }
            // Exact or not at all. Foundation's own decoding drops a byte order
            // mark, and the text would then differ from its file.
            let text = String(decoding: data, as: UTF8.self)
            guard text.utf8.elementsEqual(data) else { return nil }
            contents[name] = (data, text)
            return contents[name]
        }
        var lost = Dictionary(grouping: everyID.filter { looking[$0] != nil && found[$0] == nil }) { looking[$0]?.hash ?? "" }
        var new: [String] = []
        for name in unclaimed {
            guard let content = read(name) else {
                note(unread: name, files[name], in: &outcome)
                continue
            }
            let hash = Self.hash(content.data)
            if let id = lost[hash]?.first {
                lost[hash]?.removeFirst()
                found[id] = name
            } else {
                new.append(name)
            }
        }

        // Known notes, in index order so a load comes out in that order.
        for id in everyID {
            guard var entry = entries[id] else { continue }
            guard let name = found[id], let info = files[name] else {
                guard looking[id] != nil else { continue }
                drop(id, entry, isLoading: isLoading, now: now, list: &list, position: &position,
                     changed: &changed, outcome: &outcome)
                continue
            }
            entry.file = name
            entry.missingSince = nil

            if entry.text != nil, entry.stamp == info.stamp {
                if position[id] == nil, !deleting.contains(id), let text = entry.text,
                   !Note(text: text).isBlank {
                    // Out of the list without having been deleted. The file is
                    // still a note.
                    position[id] = list.count
                    list.append(entry.details.note(id: id, text: text))
                    changed = true
                }
                entries[id] = entry
                continue
            }

            guard let content = read(name) else {
                // Known but unreadable for now. What Jot has stays on screen,
                // and the old stamp keeps a save from going over the file.
                note(unread: name, info, in: &outcome)
                entries[id] = entry
                continue
            }
            let before = entry.text
            guard let at = position[id] else {
                entry.text = content.text
                entry.hash = Self.hash(content.data)
                entry.stamp = info.stamp
                if Note(text: content.text).isBlank {
                    // An empty file is not a note, and is not Jot's to remove.
                    entries[id] = nil
                } else {
                    entries[id] = entry
                    let at = isLoading ? list.count : self.place(for: id, in: list)
                    list.insert(entry.details.note(id: id, text: content.text), at: at)
                    if at == list.count - 1 { position[id] = at } else { position = Self.positions(in: list) }
                    changed = true
                }
                continue
            }
            let mine = list[at]
            if mine.text != content.text, let before, mine.text != before, !mine.isBlank {
                // Changed on both sides. The file keeps the note; what Jot had
                // becomes a new one, and only once that is on disk does the
                // original give way.
                guard let copy = writeConflictCopy(of: mine, named: name, now: now) else {
                    entries[id] = entry
                    continue
                }
                list.append(copy)
                outcome.conflicts[id] = copy.id
            }
            if mine.text != content.text {
                list[at].text = content.text
                outcome.updated.insert(id)
                changed = true
            }
            entry.text = content.text
            entry.hash = Self.hash(content.data)
            entry.stamp = info.stamp
            entries[id] = entry
        }
        // Each copy goes right after its original.
        for (original, copy) in outcome.conflicts {
            guard let from = list.firstIndex(where: { $0.id == copy }) else { continue }
            let note = list.remove(at: from)
            let at = list.firstIndex { $0.id == original } ?? list.count - 1
            list.insert(note, at: min(at + 1, list.count))
        }

        if isLoading, !hadIndex {
            // No order to go by, so the one last worked on ends up last, which
            // is the one Jot opens.
            new.sort { ages(files[$0]) < ages(files[$1]) }
        }
        for name in new {
            guard let content = contents[name], let info = files[name], !Note(text: content.text).isBlank else { continue }
            add(name, content: content, info: info, known: fromDisk[name.lowercased()], to: &list)
            changed = true
        }

        if isLoading { order = order.filter { entries[$0] != nil } + list.map(\.id).filter { !ordered.contains($0) } }
        if changed || isLoading { outcome.notes = list }
        outcome.unreadable.sort()
        if !outcome.downloading.isEmpty { outcome.needsRecheck = true }
        return outcome

        func ages(_ info: FileInfo?) -> Double {
            info.map { Double($0.stamp.seconds) + Double($0.stamp.nanoseconds) / 1e9 } ?? 0
        }
    }

    private static func positions(in list: [Note]) -> [UUID: Int] {
        Dictionary(list.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// Where a note that has only now become readable goes: after the nearest
    /// one it used to follow.
    private func place(for id: UUID, in list: [Note]) -> Int {
        guard let at = order.firstIndex(of: id) else { return list.count }
        let position = Self.positions(in: list)
        return order[..<at].reversed().lazy.compactMap { position[$0] }.first.map { $0 + 1 } ?? 0
    }

    private func note(unread name: String, _ info: FileInfo?, in outcome: inout Outcome) {
        if info?.isDownloaded == false {
            outcome.downloading.append(name)
            try? FileManager.default.startDownloadingUbiquitousItem(at: url(name))
        } else {
            outcome.unreadable.append(name)
        }
    }

    /// The file behind `id` is not there.
    private func drop(
        _ id: UUID, _ entry: Entry, isLoading: Bool, now: Date, list: inout [Note], position: inout [UUID: Int],
        changed: inout Bool, outcome: inout Outcome
    ) {
        guard !isLoading, entry.text != nil else {
            // The index can get to a new Mac before the files do. A file that
            // turns up later is still this note.
            if entry.file.isEmpty { entries[id] = nil } else { depart(id, entry) }
            outcome.missing.insert(id)
            return
        }
        guard let at = position[id] else {
            depart(id, entry)
            return
        }
        if list[at].text != entry.text {
            // Being edited here. The next save puts the file back.
            entries[id]?.stamp = nil
            return
        }
        let since = entry.missingSince ?? now
        guard now.timeIntervalSince(since) >= Self.missingGrace else {
            entries[id]?.missingSince = since
            outcome.needsRecheck = true
            return
        }
        depart(id, entry)
        outcome.removed.append(list.remove(at: at))
        position = Self.positions(in: list)
        changed = true
    }

    private func depart(_ id: UUID, _ entry: Entry) {
        departed[id] = (entry, order.firstIndex(of: id) ?? order.count)
        entries[id] = nil
        unnamed.remove(id)
    }

    /// A file nobody knew: a note of its own, at the end, unless the index on
    /// disk or this session remembers it.
    private func add(
        _ name: String, content: (data: Data, text: String), info: FileInfo, known: Index.Item?, to list: inout [Note]
    ) {
        let hash = Self.hash(content.data)
        var id = UUID()
        var details = Details()
        var at = list.count
        if let known, entries[known.id] == nil, !list.contains(where: { $0.id == known.id }) {
            id = known.id
            details = Details(known)
        } else if let back = departed.first(where: { $0.value.entry.file == name })
                    ?? departed.first(where: { $0.value.entry.hash == hash }),
                  !list.contains(where: { $0.id == back.key }) {
            id = back.key
            details = back.value.entry.details
            at = min(back.value.position, list.count)
        }
        departed[id] = nil
        entries[id] = Entry(file: name, hash: hash, text: content.text, details: details, stamp: info.stamp)
        list.insert(details.note(id: id, text: content.text), at: at)
    }

    // MARK: - Saving

    /// Writes what differs from the folder, and nothing else.
    ///
    /// - deleting: notes whose files should go. The caller has already put
    ///   their text somewhere safe. A note that is merely absent from `notes`
    ///   keeps its file, so a bug that empties the list cannot empty the
    ///   folder.
    /// - editing: notes still being written. A new note's file name follows
    ///   its title while it is in here and is fixed once it is not.
    func save(
        _ notes: [Note], deleting: Set<UUID> = [], editing: Set<UUID> = [], now: Date = Date(), writesIndex: Bool = true
    ) -> Outcome {
        withLock {
            var outcome = Outcome()
            var list = notes
            do {
                guard try prepareFolder() else { return unavailable(notes) }
                if hasMoved(notes, deleting: deleting) {
                    outcome = try reconcile(notes, deleting: deleting, now: now)
                    list = outcome.notes ?? notes
                }
            } catch {
                return unavailable(notes)
            }

            taken = namesInUse()
            var seen = Set<UUID>()
            for at in list.indices {
                if !seen.insert(list[at].id).inserted {
                    // Two notes with one id would take turns writing one file.
                    let twin = list[at]
                    list[at] = Details(twin).note(id: UUID(), text: twin.text)
                    seen.insert(list[at].id)
                    outcome.notes = list
                }
                write(list[at], editing: editing.contains(list[at].id))
            }
            for id in deleting where !seen.contains(id) { remove(id) }
            outcome.unsaved = unsaved(in: list)
            if writesIndex { outcome.indexSaved = writeIndex(for: list) }
            return outcome
        }
    }

    /// Whether anything this save would touch is no longer as Jot left it.
    private func hasMoved(_ notes: [Note], deleting: Set<UUID>) -> Bool {
        if Self.info(at: indexURL)?.stamp != indexStamp { return true }
        let touched = notes.filter { entries[$0.id] != nil && entries[$0.id]?.text != $0.text }.map(\.id) + deleting
        return touched.contains { id in
            guard let entry = entries[id], let stamp = entry.stamp else { return false }
            return Self.info(at: url(entry.file))?.stamp != stamp
        }
    }

    private func namesInUse() -> Set<String> {
        var names = Set(((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).map { $0.lowercased() })
        for entry in entries.values { names.insert(entry.file.lowercased()) }
        return names
    }

    private func write(_ note: Note, editing: Bool) {
        defer { if !editing { unnamed.remove(note.id) } }
        guard var entry = entries[note.id] else {
            guard !note.isBlank else { return }
            // A name it had before, or is asked to have, is not one to change.
            let earlier = preferredNames[note.id] ?? departed[note.id]?.entry.file
            guard let made = create(note, preferring: earlier) else { return }
            entries[note.id] = made
            departed[note.id] = nil
            if earlier == nil { unnamed.insert(note.id) }
            return
        }

        if note.isBlank {
            // Blank notes have no file. The entry stays, so text typed next
            // goes back under the same name. A file that was already empty is
            // somebody else's.
            guard entry.stamp != nil, entry.text != note.text, !Note(text: entry.text ?? "").isBlank else { return }
            guard delete(entry) else { return }
            entry.stamp = nil
            entry.text = note.text
        } else if entry.stamp == nil {
            taken.remove(entry.file.lowercased())
            guard let made = create(note, preferring: unnamed.contains(note.id) ? nil : entry.file) else { return }
            entry = made
        } else {
            if unnamed.contains(note.id) { rename(&entry, toMatch: note) }
            if entry.text != note.text, let made = replace(entry, with: note.text) {
                (entry.hash, entry.stamp, entry.text) = (made.hash, made.stamp, note.text)
            }
        }
        entries[note.id] = entry
    }

    private func remove(_ id: UUID) {
        guard let entry = entries[id] else { return }
        if entry.stamp != nil, !Note(text: entry.text ?? "").isBlank {
            // Left in place if it would not go: a note that comes back is
            // better than one that is neither here nor there.
            guard delete(entry) else { return }
        }
        depart(id, entry)
    }

    /// Gives the note's file the name its title asks for now, numbered if
    /// another file has it. Returns the name it ends up with, nil if the note
    /// has no file or it would not move.
    func renameToMatchTitle(_ note: Note, in notes: [Note]) -> String? {
        withLock {
            guard (try? prepareFolder()) == true, var entry = entries[note.id], let stamp = entry.stamp,
                  Self.info(at: url(entry.file))?.stamp == stamp
            else { return nil }
            taken = namesInUse()
            guard rename(&entry, toMatch: note) else { return nil }
            unnamed.remove(note.id)
            entries[note.id] = entry
            _ = writeIndex(for: notes)
            return entry.file
        }
    }

    @discardableResult
    private func rename(_ entry: inout Entry, toMatch note: Note) -> Bool {
        let base = NoteExporter.sanitizedBaseName(NoteExporter.exportTitle(for: note))
        guard entry.file != "\(base).\(NoteExporter.fileExtension)" else { return true }
        taken.remove(entry.file.lowercased())
        defer { taken.insert(entry.file.lowercased()) }
        for _ in 0..<20 {
            let name = NoteExporter.numbered(base, takenLowercased: taken)
            if name == entry.file { return true }
            let from = url(entry.file), to = url(name)
            var code: Int32 = -1
            coordinate(moving: from, to: to) {
                code = Self.moveWithoutReplacing(from, to)
            }
            if code == 0 {
                entry.file = name
                return true
            }
            guard code == EEXIST else { return false }
            // A name this disk treats as the same, or one just taken.
            taken.insert(name.lowercased())
        }
        return false
    }

    private func writeConflictCopy(of note: Note, named file: String, now: Date) -> Note? {
        let original = NoteExporter.sanitizedBaseName((file as NSString).deletingPathExtension)
        let base = "\(original) (conflict \(Self.conflictFormatter.string(from: now)))"
        // The original keeps the pin, the tie and the date: there is one of each.
        let copy = Note(text: note.text, fontName: note.fontName, fontSize: note.fontSize, cardHeight: note.cardHeight)
        taken = namesInUse()
        guard let made = create(copy, base: base) else { return nil }
        entries[copy.id] = made
        return copy
    }

    /// Writes `note`'s text as a conflict copy beside its file, for text that
    /// turns up after the fact: something Jot could not save before it quit,
    /// or a second version met while moving folders.
    func addConflictCopy(of note: Note, now: Date = Date()) -> Note? {
        withLock {
            guard (try? prepareFolder()) == true else { return nil }
            let name = entries[note.id]?.file ?? NoteExporter.exportTitle(for: note)
            return writeConflictCopy(of: note, named: name, now: now)
        }
    }

    // MARK: - Index writing

    /// Writes the index even with nothing to put in it, which marks the folder
    /// as one Jot keeps notes in. Without it, an empty folder looks like one
    /// whose disk is missing.
    func markAsLibrary(_ notes: [Note]) -> Bool {
        withLock { writeIndex(for: notes, evenIfEmpty: true) }
    }

    private func writeIndex(for notes: [Note], evenIfEmpty: Bool = false) -> Bool {
        var items: [Index.Item] = []
        var ids: [UUID] = []
        for note in notes {
            guard var entry = entries[note.id], entry.stamp != nil else { continue }
            entry.details = Details(note)
            entries[note.id] = entry
            ids.append(note.id)
        }
        // Files that are there but not in the list (unreadable just now) stay
        // after whatever they used to follow.
        let listed = Set(ids)
        for (at, id) in order.enumerated() where !listed.contains(id) {
            guard let entry = entries[id], entry.stamp != nil || entry.text == nil else { continue }
            let before = order[..<at].last { ids.contains($0) }
            ids.insert(id, at: before.flatMap { ids.firstIndex(of: $0) }.map { $0 + 1 } ?? 0)
        }
        for id in ids {
            guard let entry = entries[id] else { continue }
            let d = entry.details
            items.append(Index.Item(id: id, file: entry.file, hash: entry.hash, fontName: d.fontName, fontSize: d.fontSize,
                                    cardHeight: d.cardHeight, pin: d.pin, context: d.context, daily: d.daily))
        }
        order = ids
        let index = Index(version: Self.indexVersion, notes: items)
        if index == writtenIndex, indexStamp != nil { return true }
        if items.isEmpty, indexStamp == nil, !evenIfEmpty { return true }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        do {
            let data = try encoder.encode(index)
            var stamp: Stamp?
            try coordinate(writing: indexURL, options: .forReplacing) { target in
                stamp = try self.writeTemporary(data, like: nil) { temporary in
                    Darwin.rename(temporary.path, target.path)
                }
            }
            indexStamp = stamp
            writtenIndex = index
            return true
        } catch {
            NSLog("Jot: could not write the notes index: \(error)")
            return false
        }
    }

    // MARK: - Files

    func url(_ name: String) -> URL { folder.appendingPathComponent(name, isDirectory: false) }

    private func folderExists() -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    /// False when the folder is not there and is not Jot's to make.
    private func prepareFolder() throws -> Bool {
        if !folderExists() {
            guard createsFolder else { return false }
            for id in entries.keys { entries[id]?.stamp = nil }
            indexStamp = nil
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        return true
    }

    /// The notes in the folder, by file name. Subfolders are not looked into.
    private func listFiles() throws -> [String: FileInfo] {
        var result: [String: FileInfo] = [:]
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) {
            // Before macOS stores evicted files as themselves, iCloud left a
            // hidden placeholder: the note exists, only not here yet.
            if name.hasPrefix("."), name.hasSuffix(".icloud") {
                let real = String(name.dropFirst().dropLast(".icloud".count))
                if Self.isNoteFile(real), result[real] == nil {
                    result[real] = FileInfo(stamp: Stamp(seconds: 0, nanoseconds: 0, size: -1, inode: 0), isDownloaded: false)
                }
                continue
            }
            guard Self.isNoteFile(name), let info = Self.info(at: url(name)) else { continue }
            result[name] = info
        }
        return result
    }

    /// Nil for anything that is not a regular file.
    private static func info(at url: URL) -> FileInfo? {
        var s = stat()
        guard stat(url.path, &s) == 0, s.st_mode & S_IFMT == S_IFREG else { return nil }
        return FileInfo(
            stamp: Stamp(seconds: s.st_mtimespec.tv_sec, nanoseconds: s.st_mtimespec.tv_nsec, size: s.st_size, inode: s.st_ino),
            isDownloaded: s.st_flags & UInt32(SF_DATALESS) == 0)
    }

    private func readFile(_ name: String, coordinated: Bool) -> Data? {
        guard coordinates, coordinated else { return try? Data(contentsOf: url(name)) }
        var data: Data?
        var error: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url(name), options: .withoutChanges, error: &error) {
            data = try? Data(contentsOf: $0)
        }
        return data
    }

    private struct Written {
        var hash: String
        var stamp: Stamp
    }

    /// Writes a new file and never replaces one. A name that turns out to be
    /// taken gets a number, as does one the disk considers the same.
    private func create(_ note: Note, preferring preferred: String? = nil, base: String? = nil) -> Entry? {
        let data = Data(note.text.utf8)
        let base = base ?? NoteExporter.sanitizedBaseName(NoteExporter.exportTitle(for: note))
        for _ in 0..<20 {
            let name = preferred.flatMap { taken.contains($0.lowercased()) ? nil : $0 }
                ?? NoteExporter.numbered(base, takenLowercased: taken)
            taken.insert(name.lowercased())
            var code: Int32 = 0
            do {
                var stamp: Stamp?
                try coordinate(writing: url(name), options: .forReplacing) { target in
                    stamp = try self.writeTemporary(data, like: nil) { temporary in
                        code = Self.moveWithoutReplacing(temporary, target)
                        return code
                    }
                }
                guard let stamp else { return nil }
                return Entry(file: name, hash: Self.hash(data), text: note.text, details: Details(note), stamp: stamp)
            } catch {
                guard code == EEXIST else {
                    NSLog("Jot: could not write \(url(name).path): \(error)")
                    return nil
                }
            }
        }
        return nil
    }

    /// Replaces a file in one step, provided it is still the one Jot knows.
    private func replace(_ entry: Entry, with text: String) -> Written? {
        let data = Data(text.utf8)
        var stamp: Stamp?
        do {
            try coordinate(writing: url(entry.file), options: .forReplacing) { target in
                // Through a link, so the link stays one.
                let target = target.resolvingSymlinksInPath()
                guard Self.info(at: target)?.stamp == entry.stamp else { return }
                if target.deletingLastPathComponent().path != self.folder.resolvingSymlinksInPath().path {
                    // Linked in from elsewhere, maybe another disk, where a
                    // temporary file from here cannot be moved to.
                    try data.write(to: target, options: .atomic)
                    stamp = Self.info(at: target)?.stamp
                    return
                }
                stamp = try self.writeTemporary(data, like: target) { Darwin.rename($0.path, target.path) }
            }
        } catch {
            NSLog("Jot: could not write \(entry.file): \(error)")
        }
        return stamp.map { Written(hash: Self.hash(data), stamp: $0) }
    }

    private func delete(_ entry: Entry) -> Bool {
        var gone = false
        try? coordinate(writing: url(entry.file), options: .forDeleting) { target in
            // Changed since Jot read it: not the text that was deleted.
            guard let stamp = Self.info(at: target)?.stamp else { gone = true; return }
            guard stamp == entry.stamp else { return }
            gone = unlink(target.path) == 0
            if gone { self.taken.remove(entry.file.lowercased()) }
        }
        return gone
    }

    /// Writes beside the notes, out of sight, then lets `place` move the file
    /// in. The stamp is taken before the move, so that a change made straight
    /// afterwards by somebody else is still seen as one.
    private func writeTemporary(_ data: Data, like original: URL?, place: (URL) -> Int32) throws -> Stamp {
        try FileManager.default.createDirectory(at: privateDirectory, withIntermediateDirectories: true)
        let temporary = privateDirectory.appendingPathComponent("tmp-\(UUID().uuidString)")
        defer { unlink(temporary.path) }
        guard FileManager.default.createFile(atPath: temporary.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        let handle = try FileHandle(forWritingTo: temporary)
        defer { try? handle.close() }
        try handle.write(contentsOf: data)
        // The contents reach the disk before the name does, so losing power
        // leaves the old text or the new one, not an empty file.
        fsync(handle.fileDescriptor)
        if let original {
            // Finder tags, permissions and the creation date belong to the
            // note, not to one version of its text.
            copyfile(original.path, temporary.path, nil, copyfile_flags_t(COPYFILE_XATTR | COPYFILE_ACL))
            if let old = try? FileManager.default.attributesOfItem(atPath: original.path) {
                let kept = old.filter { $0.key == .creationDate || $0.key == .posixPermissions }
                try? FileManager.default.setAttributes(kept, ofItemAtPath: temporary.path)
            }
        }
        guard let stamp = Self.info(at: temporary)?.stamp else { throw CocoaError(.fileWriteUnknown) }
        let code = place(temporary)
        guard code == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code > 0 ? code : errno))
        }
        return stamp
    }

    /// 0, or an errno. `rename` alone would silently replace what is there.
    private static func moveWithoutReplacing(_ from: URL, _ to: URL) -> Int32 {
        if renamex_np(from.path, to.path, UInt32(RENAME_EXCL)) == 0 { return 0 }
        guard errno == ENOTSUP || errno == EINVAL else { return errno }
        // Some network and external disks have no such call. A hard link
        // refuses a taken name too; without links either, look first.
        if link(from.path, to.path) == 0 {
            unlink(from.path)
            return 0
        }
        if errno == EEXIST { return EEXIST }
        if access(to.path, F_OK) == 0 { return EEXIST }
        return Darwin.rename(from.path, to.path) == 0 ? 0 : errno
    }

    // MARK: - Coordination

    /// Other apps that watch the folder, iCloud above all, are told before a
    /// file changes and get to finish what they are doing with it.
    private func coordinate(writing url: URL, options: NSFileCoordinator.WritingOptions, _ body: (URL) throws -> Void) throws {
        guard coordinates else { return try body(url) }
        var problem: NSError?
        var thrown: Error?
        NSFileCoordinator().coordinate(writingItemAt: url, options: options, error: &problem) { target in
            do { try body(target) } catch { thrown = error }
        }
        if let error = thrown ?? problem { throw error }
    }

    private func coordinate(moving from: URL, to: URL, _ body: () -> Void) {
        guard coordinates else { return body() }
        let coordinator = NSFileCoordinator()
        coordinator.coordinate(writingItemAt: from, options: .forMoving, writingItemAt: to, options: .forReplacing, error: nil) { from, to in
            body()
            coordinator.item(at: from, didMoveTo: to)
        }
    }

    /// Every call that reads or writes holds the folder's lock. After two
    /// seconds the work goes ahead anyway: every write checks for itself, and
    /// a stuck process must not stop notes from being saved.
    private func withLock<T>(_ body: () -> T) -> T {
        Self.exclusively(folder) { _ in body() }
    }

    /// Keeps the app and the command-line tool from working on one folder at
    /// the same moment. Everything called from `body` shares its lock, so that
    /// a load, a change and a save can be one step. `body` is told whether the
    /// lock was had within two seconds, and can refuse to go on without it.
    ///
    /// The lock is in the temporary directory, not the notes folder, where it
    /// would be synced.
    static func exclusively<T>(_ folder: URL, _ body: (_ isLocked: Bool) throws -> T) rethrows -> T {
        let key = "jot-\(hash(Data(folder.resolvingSymlinksInPath().path.utf8)).prefix(16))"
        let held = Thread.current.threadDictionary
        // A second flock from here would wait for the first.
        if held[key] != nil { return try body(true) }
        let descriptor = open(NSTemporaryDirectory() + "\(key).lock", O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return try body(false) }
        defer { close(descriptor) }
        var isLocked = false
        for _ in 0..<200 {
            isLocked = flock(descriptor, LOCK_EX | LOCK_NB) == 0
            if isLocked { break }
            usleep(10_000)
        }
        if isLocked { held[key] = true }
        defer { held.removeObject(forKey: key) }
        return try body(isLocked)
    }

    private static let stampFormatter = formatter("yyyyMMdd-HHmmss")
    private static let conflictFormatter = formatter("yyyy-MM-dd HHmm")

    private static func formatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        // Fixed, or the calendar or digits the user has set get into file names.
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = format
        return formatter
    }
}

extension Note {
    /// The same note under an id of its own.
    func duplicate() -> Note {
        Note(text: text, fontName: fontName, fontSize: fontSize, cardHeight: cardHeight,
             pin: pin, context: context, daily: daily)
    }

    /// This note without any pin, tie or date that one of `others` already
    /// has. There is one Cmd+1 and one note for a day, so a note that comes
    /// back, or a copy, must not take them from the note using them now.
    func yielding(to others: [Note]) -> Note {
        var note = self
        for other in others where other.id != id {
            if note.pin != nil, other.pin == note.pin { note.pin = nil }
            if note.context != nil, other.context?.kind == note.context?.kind, other.context?.value == note.context?.value {
                note.context = nil
            }
            if note.daily != nil, other.daily == note.daily { note.daily = nil }
        }
        return note
    }
}
