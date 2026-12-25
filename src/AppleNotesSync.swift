import Foundation

/// A change sync wants made to Jot's own notes.
struct JotNotesEdit: Equatable, Sendable {
    /// The note to change, or the id the new note will have.
    var note: UUID
    var text: String
    /// What the note must still say for the change to be made, so nothing
    /// typed since is lost. Nil adds a new note.
    var replacing: String?
    /// Jot's own version, kept as a second note when both sides changed.
    var conflictCopy: Note?

    /// Makes the changes that still apply, and says which those were.
    static func apply(_ edits: [JotNotesEdit], to notes: inout [Note]) -> Set<UUID> {
        var applied = Set<UUID>()
        for edit in edits {
            let index = notes.firstIndex { $0.id == edit.note }
            if let expected = edit.replacing {
                guard let index, notes[index].text == expected else { continue }
                notes[index].text = edit.text
                if let copy = edit.conflictCopy { notes.insert(copy, at: index + 1) }
            } else {
                guard index == nil else { continue }
                notes.append(Note(id: edit.note, text: edit.text))
            }
            applied.insert(edit.note)
        }
        return applied
    }
}

/// Keeps notes and the "Jot" folder in Apple Notes in step.
///
/// What to do with each note is decided in `NotesSyncEngine`; this gathers
/// both sides, carries the decisions out and remembers how it ended. Jot's
/// Markdown goes over as the characters themselves, so it comes back the same.
///
/// Two rules hold whatever happens: a note removed on one side is left alone
/// on the other, and where there is doubt both versions are kept.
actor AppleNotesSync {
    static let folderName = "Jot"

    enum Mode: Sendable {
        /// Jot writes to Notes and never reads changes back, or writes over them.
        case pushOnly
        case twoWay
    }

    private let stateURL: URL
    private let mappingURL: URL
    private let library: AppleNotesLibrary
    private let folderName: String
    private let now: @Sendable () -> Date
    private var state: NotesSyncState

    /// The state file sits beside 1.7's `apple-notes-map.json`, which is read
    /// once and never changed, so going back to 1.7 still works.
    init(
        mappingURL: URL = NoteStore.defaultFileURL()
            .deletingLastPathComponent()
            .appendingPathComponent("apple-notes-map.json"),
        library: AppleNotesLibrary = ScriptedAppleNotes(),
        folderName: String = AppleNotesSync.folderName,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.mappingURL = mappingURL
        self.stateURL = mappingURL.deletingLastPathComponent().appendingPathComponent("apple-notes-sync.json")
        self.library = library
        self.folderName = folderName
        self.now = now
        self.state = NotesSyncState.load(from: stateURL, oldMapping: mappingURL)
    }

    /// osascript echoes a trailing newline after the value a script returns.
    ///
    /// Storing that unnoticed is what made every sync duplicate the whole
    /// library: the id went into the mapping as "x-coredata://…\n", the next
    /// run asked Notes for `note id "x-coredata://…\n"`, Notes could not find
    /// it, and the code did the reasonable thing for a note that no longer
    /// exists — made a new one. Every time.
    static func normalizeIdentifier(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    // MARK: - HTML

    /// Apple Notes takes HTML for a note body.
    ///
    /// `attachmentsDirectory` is overridable so this is testable without
    /// touching the real notes directory.
    static func htmlBody(
        for note: Note,
        attachmentsBase: URL = Attachments.baseURL
    ) -> String {
        NotesText.lines(note.text)
            .map { htmlForLine($0.raw, attachmentsBase: attachmentsBase) }
            .joined()
    }

    private static func htmlForLine(_ line: String, attachmentsBase: URL) -> String {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        let references = Attachments.references(in: trimmed)

        // A line that is *only* an image reference embeds as a real <img>,
        // which Notes turns into a genuine inline image and attachment on its
        // side. A line mixing text and an image reference — not something the
        // editor itself produces, since inserting an image always puts it on
        // its own line — falls back to escaped text below, so nothing is ever
        // silently dropped even if that assumption turns out to be wrong.
        if references.count == 1,
           references[0].range.length == (trimmed as NSString).length,
           let imageTag = imgTag(for: references[0], base: attachmentsBase) {
            return "<div>\(imageTag)</div>"
        }

        return "<div>\(trimmed.isEmpty ? "<br>" : keepingSpaces(escape(line)))</div>"
    }

    /// HTML collapses runs of spaces and drops leading ones, which flattened
    /// every nested list on its way over.
    private static func keepingSpaces(_ line: String) -> String {
        var out = "", run = 0
        func flush(atStart: Bool) {
            guard run > 0 else { return }
            out += String(repeating: "&nbsp;", count: atStart ? run : run - 1) + (atStart ? "" : " ")
            run = 0
        }
        for character in line {
            switch character {
            case " ": run += 1
            case "\t": run += 4
            default:
                flush(atStart: out.isEmpty)
                out.append(character)
            }
        }
        return out
    }

    /// Notes has no attachment API over AppleScript. A base64 data URI in the
    /// body HTML is the documented, commonly-used workaround — Notes decodes
    /// it into a real inline image (and a real attachment) when the note is
    /// created, not just inert markup.
    ///
    /// Every image Jot saves is a PNG (see Attachments.save), so the MIME
    /// type is not detected — it is simply what is always written.
    private static func imgTag(for reference: ImageReference, base: URL) -> String? {
        guard let base64 = base64(of: reference.path, base: base) else { return nil }
        return "<img src=\"data:image/png;base64,\(base64)\">"
    }

    private static func base64(of path: String, base: URL) -> String? {
        (try? Data(contentsOf: base.appendingPathComponent(path)))?.base64EncodedString()
    }

    /// The pictures a text refers to, as they are sent over.
    private static func pictures(in texts: [String], base: URL) -> Set<String> {
        let paths = Set(texts.flatMap { NotesText.lines($0).compactMap { NotesText.imagePath($0.raw) } })
        return Set(paths.compactMap { base64(of: $0, base: base) })
    }

    static func escape(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// AppleScript string literals escape only backslash and double quote.
    static func appleScriptLiteral(_ text: String) -> String {
        let escaped = text
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    // MARK: - Syncing

    /// A note sync will not write to, mentioned once and not again until the
    /// reason changes.
    struct Notice: Equatable, Sendable {
        var title: String
        var reason: NotesRefusal
    }

    struct Result: Sendable {
        /// Notes added to and changed in Apple Notes.
        var created = 0
        var updated = 0
        var failed = 0
        /// Notes changed in and added to Jot.
        var pulled = 0
        var added = 0
        var conflicts = 0
        /// Changed while sync was looking at them; the next sync picks them up.
        var postponed = 0
        var notices: [Notice] = []
        /// Set when Notes could not be reached or stopped answering. Not
        /// logged here; that is up to whoever shows the result.
        var problem: String?
    }

    private var isRunning = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    /// One-way push of these notes.
    @discardableResult
    func sync(_ notes: [Note]) async -> Result {
        let result = await sync(mode: .pushOnly, notes: { notes }, apply: { _ in [] })
        if let problem = result.problem { NSLog("Jot: Apple Notes sync stopped: \(problem)") }
        return result
    }

    /// Syncs once. A second call waits for the first, and only then asks for
    /// the notes: a list taken earlier would undo what the first one pulled.
    ///
    /// `apply` makes the changes in Jot and returns the ids it made them to,
    /// as `JotNotesEdit.apply` does. It must have saved them to disk before
    /// returning, because the record of the sync is written straight after.
    /// It is never called in `.pushOnly`.
    @discardableResult
    func sync(
        mode: Mode,
        attachmentsBase: URL = Attachments.baseURL,
        notes: @Sendable () async -> [Note],
        apply: @Sendable ([JotNotesEdit]) async -> Set<UUID>
    ) async -> Result {
        while isRunning {
            await withCheckedContinuation { waiting.append($0) }
        }
        isRunning = true
        defer {
            isRunning = false
            if !waiting.isEmpty { waiting.removeFirst().resume() }
        }

        var result = Result()
        do {
            try await pass(twoWay: mode == .twoWay, base: attachmentsBase, jot: await notes(), apply: apply, result: &result)
        } catch {
            result.problem = error.localizedDescription
            result.failed = max(result.failed, 1)
        }
        state.save(to: stateURL)
        return result
    }

    private struct Push {
        var note: Note
        /// Nil to make a new note.
        var basis: AppleNote?
        var html: String
    }

    private func pass(
        twoWay: Bool, base: URL, jot: [Note],
        apply: @Sendable ([JotNotesEdit]) async -> Set<UUID>,
        result: inout Result
    ) async throws {
        let mine = Dictionary(jot.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        // Several accounts can each have a "Jot" folder. The right one is
        // where the notes Jot already knows are.
        let known = Set(state.links.map(\.notes))
        let folder = try await library.folders(named: folderName, knownID: state.folderID)
            .enumerated()
            .max { a, b in
                let left = a.element.notes.filter { known.contains($0.id) }.count
                let right = b.element.notes.filter { known.contains($0.id) }.count
                return left == right ? a.offset > b.offset : left < right
            }?.element
        if let folder { state.folderID = folder.id }
        let stubs = Dictionary((folder?.notes ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        var refused: [String: NotesRefusal] = [:]
        var titles: [String: String] = [:]
        func refuse(_ id: String, _ title: String, _ reason: NotesRefusal) {
            refused[id] = reason
            titles[id] = title
        }

        // Which notes need reading. Most have not changed on either side.
        var links = state.links
        for index in links.indices {
            // Decided before looking for matches: if every Jot id changed, as
            // when the notes folder's index is lost, these are the notes the
            // new ids have to be paired with.
            let isHere = mine[links[index].jot] != nil
            if !isHere { links[index].gone = .here }
            // Back from Recently Deleted, here or there: the same id returns.
            if links[index].gone == .here, isHere { links[index].gone = nil }
            if links[index].gone == .there, stubs[links[index].notes] != nil { links[index].gone = nil }
        }
        let linkedHere = Set(links.map(\.jot))
        var linkedThere = Set(links.filter { $0.gone != .here }.map(\.notes))
        var unlinkedHere = jot.filter { !linkedHere.contains($0.id) && !$0.isBlank }

        var wanted: [String] = []
        for link in links {
            guard link.gone == nil, let note = mine[link.jot], let stub = stubs[link.notes], !stub.locked else { continue }
            if let agreed = link.agreed, link.modified == stub.modified,
               agreed.jot == note.text || NotesText.jotKey(agreed.jot) == NotesText.jotKey(note.text) {
                if link.held != nil { refuse(link.notes, note.title, .notStored) }
                continue
            }
            wanted.append(link.notes)
        }
        let deletedHere = Set(links.filter { $0.gone == .here }.map(\.notes))
        // Linked to a note that is not there. Setting up iCloud again gives
        // every note a new id, so it may be there under another one.
        let adrift = links.indices.filter {
            stubs[links[$0].notes] == nil && mine[links[$0].jot].map { !$0.isBlank } == true
        }
        for stub in folder?.notes ?? [] where !linkedThere.contains(stub.id) {
            if stub.locked {
                if twoWay, !deletedHere.contains(stub.id) { refuse(stub.id, "A note in Apple Notes", .locked) }
            } else if !unlinkedHere.isEmpty || ((twoWay || !adrift.isEmpty) && !deletedHere.contains(stub.id)) {
                wanted.append(stub.id)
            }
        }
        let asked = Set(wanted)
        var contents: [String: AppleNote] = [:]
        for start in stride(from: 0, to: wanted.count, by: 50) {
            for var note in try await library.read(Array(wanted[start..<min(start + 50, wanted.count)])) {
                // Sharing a folder shares what is in it.
                if folder?.shared == true { note.shared = true }
                contents[note.id] = note
            }
        }

        if !adrift.isEmpty {
            var found: [String: [AppleNote]] = [:]
            for stub in folder?.notes ?? [] where !linkedThere.contains(stub.id) && !deletedHere.contains(stub.id) {
                guard let note = contents[stub.id], !note.locked, !NotesText.isBlank(note.text) else { continue }
                found[NotesText.matchKey(notes: note.text), default: []].append(note)
            }
            for index in adrift {
                // What Notes last held, which an edit in Jot does not change.
                guard let last = links[index].held ?? links[index].agreed?.notes else { continue }
                let key = NotesText.matchKey(notes: last)
                guard let at = found[key]?.firstIndex(where: { NotesText.notesKey($0.text) == NotesText.notesKey(last) }),
                      let note = found[key]?.remove(at: at) else { continue }
                links[index].notes = note.id
                links[index].gone = nil
                links[index].modified = nil
                linkedThere.insert(note.id)
            }
        }

        var pushes: [Push] = []
        var edits: [JotNotesEdit] = []
        /// How each link will look once its edit has been made.
        var pending: [UUID: NotesSyncState.Link] = [:]
        var kept: [NotesSyncState.Link] = []

        for var link in links {
            let note = mine[link.jot]
            let stub = stubs[link.notes]
            if let note, let stub {
                if stub.locked {
                    refuse(link.notes, note.title, .locked)
                    kept.append(link)
                    continue
                }
                guard asked.contains(link.notes) else {
                    kept.append(link)
                    continue
                }
                guard let theirs = contents[link.notes], !theirs.locked else {
                    refuse(link.notes, note.title, contents[link.notes] == nil ? .unreadable : .locked)
                    kept.append(link)
                    continue
                }
                let pictures = { Self.pictures(in: [note.text, link.agreed?.jot ?? ""], base: base) }
                let wrong = NotesGuard.refusal(for: theirs, written: link.shape, ownImages: pictures)
                let action = NotesSyncEngine.decide(
                    linked: true, agreed: link.agreed, held: link.held,
                    jot: note.text, notes: theirs.text, twoWay: twoWay
                )
                switch action {
                case .agree:
                    settle(&link, jot: note.text, with: theirs, refusal: wrong)
                case .push:
                    if let wrong {
                        refuse(link.notes, note.title, wrong)
                    } else {
                        pushes.append(Push(note: note, basis: theirs, html: Self.htmlBody(for: note, attachmentsBase: base)))
                    }
                case .pull, .conflict:
                    let foreign = NotesGuard.hasForeignObjects(theirs, written: link.shape, ownImages: pictures)
                    let merge = NotesText.merge(jot: note.text, notes: theirs.text, foreignObjects: foreign)
                    var settled = link
                    settle(&settled, jot: merge.text, with: theirs, refusal: wrong)
                    if merge.text == note.text {
                        // Only something like a tag differed.
                        link = settled
                    } else {
                        pending[note.id] = settled
                        edits.append(JotNotesEdit(
                            note: note.id, text: merge.text, replacing: note.text,
                            conflictCopy: action == .conflict || merge.losesText
                                ? Note(text: NotesSyncEngine.conflictCopy(of: note, at: now())) : nil
                        ))
                    }
                case .leaveEdited:
                    refuse(link.notes, note.title, .edited)
                default:
                    if link.held != nil { refuse(link.notes, note.title, .notStored) }
                    // An edit left unread must still look new next time.
                    if let agreed = link.agreed, NotesText.notesKey(theirs.text) == NotesText.notesKey(agreed.notes) {
                        link.modified = trusted(theirs.modified)
                    }
                }
                kept.append(link)
            } else {
                switch NotesSyncEngine.decide(
                    linked: true, agreed: link.agreed, jot: note?.text, notes: stub.map { _ in "" }, twoWay: twoWay
                ) {
                case .unlinkHere:
                    link.gone = .here
                    // Text the user deleted has no business staying in this
                    // file. Without it a restored note is compared afresh.
                    link.agreed = nil
                    link.held = nil
                    link.modified = nil
                    kept.append(link)
                case .unlinkThere:
                    link.gone = .there
                    kept.append(link)
                    // Silence would leave the user thinking the edit went over.
                    if let note, !note.isBlank, link.agreed.map({ NotesText.jotKey($0.jot) != NotesText.jotKey(note.text) }) ?? true {
                        refuse(link.notes, note.title, .deleted)
                    }
                default:
                    break
                }
            }
        }
        links = kept

        // A note already over there with the same words is the same note: the
        // record was lost, or the last sync was cut off before saving it.
        var strangers: [String: [AppleNote]] = [:]
        for stub in folder?.notes ?? [] where !linkedThere.contains(stub.id) {
            guard let note = contents[stub.id], !note.locked, !NotesText.isBlank(note.text) else { continue }
            strangers[NotesText.matchKey(notes: note.text), default: []].append(note)
        }
        unlinkedHere.removeAll { note in
            let key = NotesText.matchKey(jot: note.text)
            guard let index = strangers[key]?.firstIndex(where: { NotesText.same(jot: note.text, notes: $0.text) }),
                  let found = strangers[key]?.remove(at: index) else { return false }
            var link = NotesSyncState.Link(jot: note.id, notes: found.id)
            settle(&link, jot: note.text, with: found, refusal: NotesGuard.refusal(
                for: found, written: nil, ownImages: { Self.pictures(in: [note.text], base: base) }
            ))
            links.removeAll { $0.notes == found.id }
            links.append(link)
            return true
        }
        pushes += unlinkedHere.map { Push(note: $0, basis: nil, html: Self.htmlBody(for: $0, attachmentsBase: base)) }

        if twoWay {
            let left = Set(strangers.values.flatMap { $0 }.map(\.id)).subtracting(links.map(\.notes))
            for stub in folder?.notes ?? [] where left.contains(stub.id) {
                guard let theirs = contents[stub.id] else { continue }
                let id = UUID()
                let wrong = NotesGuard.refusal(for: theirs, written: nil, ownImages: { [] })
                let text = NotesText.merge(
                    jot: "", notes: theirs.text,
                    foreignObjects: NotesGuard.hasForeignObjects(theirs, written: nil, ownImages: { [] })
                ).text
                var link = NotesSyncState.Link(jot: id, notes: theirs.id)
                settle(&link, jot: text, with: theirs, refusal: wrong)
                pending[id] = link
                edits.append(JotNotesEdit(note: id, text: text))
            }
        }

        state.links = links
        if !edits.isEmpty {
            // Jot first. The record must never say Jot has something it does
            // not, or the next push would write the old text over the new.
            let applied = await apply(edits)
            for edit in edits {
                guard applied.contains(edit.note), let link = pending[edit.note] else {
                    result.postponed += 1
                    continue
                }
                state.links.removeAll { $0.jot == edit.note }
                state.links.append(link)
                if edit.replacing == nil {
                    result.added += 1
                } else if let copy = edit.conflictCopy {
                    result.conflicts += 1
                    pushes.append(Push(note: copy, basis: nil, html: Self.htmlBody(for: copy, attachmentsBase: base)))
                } else {
                    result.pulled += 1
                }
            }
            state.save(to: stateURL)
        }

        if let folder, folder.shared, pushes.contains(where: { $0.basis == nil }) {
            // A new note would be published to everyone in the folder.
            refuse(folder.id, "The \(folderName) folder", .shared)
            pushes.removeAll { $0.basis == nil }
        }

        // Said before writing, so a failure below does not swallow it. A
        // reason still standing is not repeated.
        func report() {
            result.notices = refused.filter { state.reported[$0.key] != $0.value.rawValue }
                .map { Notice(title: titles[$0.key] ?? "", reason: $0.value) }
                .sorted { $0.title < $1.title }
        }
        defer { state.reported = refused.mapValues(\.rawValue) }
        report()

        guard !pushes.isEmpty else { return }
        let folderID: String
        if let folder {
            folderID = folder.id
        } else {
            folderID = try await library.makeFolder(named: folderName)
            state.folderID = folderID
        }
        for batch in Self.batches(pushes, size: { $0.html.utf8.count }) {
            let answers: [AppleNoteWriteResult]
            do {
                answers = try await library.write(batch.map { push in
                    push.basis.map { .update(basis: $0, html: push.html) } ?? .create(html: push.html)
                }, folderID: folderID)
            } catch {
                result.failed += batch.count
                throw error
            }
            for (push, answer) in zip(batch, answers) {
                switch answer {
                case .moved:
                    result.postponed += 1
                case .failed(let message):
                    result.failed += 1
                    NSLog("Jot: Apple Notes would not save a note: \(message)")
                case .written(let id, let theirs):
                    if push.basis == nil { result.created += 1 } else { result.updated += 1 }
                    if record(push.note, as: id, readBack: theirs) == false {
                        refuse(id, push.note.title, .notStored)
                    }
                }
            }
            report()
            // After every batch, so being quit half way costs one batch.
            state.save(to: stateURL)
        }
    }

    private func settle(_ link: inout NotesSyncState.Link, jot: String, with theirs: AppleNote, refusal: NotesRefusal?) {
        link.agreed = NotesAgreement(jot: jot, notes: theirs.text)
        link.held = nil
        link.modified = trusted(theirs.modified)
        // Only what has just been shown to be Jot's own may be written over.
        if refusal == nil { link.shape = NotesGuard.shape(of: theirs) }
    }

    /// Records a write. False when Notes did not keep the text as sent.
    private func record(_ note: Note, as id: String, readBack theirs: AppleNote?) -> Bool {
        let old = state.links.firstIndex { $0.jot == note.id }
        var link = old.map { state.links[$0] } ?? NotesSyncState.Link(jot: note.id, notes: id)
        if let old { state.links.remove(at: old) }
        defer { state.links.append(link) }

        // Not known how it ended. The next sync reads it and finds out.
        link.modified = nil
        guard let theirs else { return true }

        let sent = NotesText.lines(note.text).filter { NotesText.imagePath($0.raw) != nil }.count
        guard NotesText.same(jot: note.text, notes: theirs.text) else {
            link.agreed = NotesAgreement(jot: note.text, notes: note.text)
            link.held = theirs.text
            link.modified = trusted(theirs.modified)
            return false
        }
        link.agreed = NotesAgreement(jot: note.text, notes: theirs.text)
        link.held = nil
        link.modified = trusted(theirs.modified)
        // More than was sent means someone added to it in that instant.
        let fits = (theirs.attachments?.count ?? .max) <= sent
        link.shape = fits ? NotesGuard.shape(of: theirs) : nil
        return true
    }

    /// Notes dates its notes to the second, so an edit in the same second as
    /// the last read would look like no edit. A date that fresh is not kept,
    /// and the note is simply read again next time.
    private func trusted(_ modified: Double) -> Double? {
        now().timeIntervalSince1970 * 1000 - modified > 2000 ? modified : nil
    }

    /// Small enough to finish well inside the time limit.
    private static func batches(_ pushes: [Push], size: (Push) -> Int) -> [[Push]] {
        var result: [[Push]] = []
        var total = 0
        for push in pushes {
            let bytes = size(push)
            if let last = result.last, last.count < 20, total + bytes <= 4_000_000 {
                result[result.count - 1].append(push)
                total += bytes
            } else {
                result.append([push])
                total = bytes
            }
        }
        return result
    }
}

// MARK: - State

/// What sync remembers between runs. Losing it is safe: notes that match are
/// paired up again, and where they differ both are kept.
struct NotesSyncState: Codable, Equatable {
    enum Side: String, Codable {
        case here, there
    }

    struct Link: Codable, Equatable {
        var jot: UUID
        var notes: String
        /// Nil for a link carried over from 1.7, which never recorded one.
        var agreed: NotesAgreement?
        /// What Notes held after a write it did not keep as written.
        var held: String?
        /// The note's date in Notes when the two last agreed.
        var modified: Double?
        var shape: NotesShape?
        /// Which side deleted its note. The link is kept so that the surviving
        /// note is not mistaken for a new one and copied back.
        var gone: Side?
    }

    var version = 1
    var folderID: String?
    var links: [Link] = []
    /// Notes id to the reason already mentioned for it.
    var reported: [String: String] = [:]

    init() {}

    /// One damaged entry costs that entry, not the file.
    private struct Lenient<Value: Decodable>: Decodable {
        var value: Value?
        init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(Int.self, forKey: .version)
        folderID = try? c.decodeIfPresent(String.self, forKey: .folderID)
        links = try c.decode([Lenient<Link>].self, forKey: .links).compactMap(\.value)
        reported = (try? c.decodeIfPresent([String: String].self, forKey: .reported)) ?? [:]
    }

    static func load(from url: URL, oldMapping: URL) -> NotesSyncState {
        if let data = try? Data(contentsOf: url) {
            if let state = try? JSONDecoder().decode(NotesSyncState.self, from: data) { return state.withoutRepeats }
            // Kept for a look later, and out of the way of the next save.
            let aside = url.appendingPathExtension("damaged")
            try? FileManager.default.removeItem(at: aside)
            try? FileManager.default.moveItem(at: url, to: aside)
        }
        // 1.7's links say which notes belong together but not what they last
        // said, so they arrive with nothing agreed.
        guard let data = try? Data(contentsOf: oldMapping),
              let mapping = try? JSONDecoder().decode([String: String].self, from: data) else { return NotesSyncState() }
        var state = NotesSyncState()
        state.links = mapping.sorted { $0.key < $1.key }.compactMap { key, value in
            // Early versions stored ids with a newline on the end.
            guard let jot = UUID(uuidString: key), let notes = AppleNotesSync.normalizeIdentifier(value) else { return nil }
            return Link(jot: jot, notes: notes)
        }
        return state.withoutRepeats
    }

    /// Two links to one note would fight over it.
    private var withoutRepeats: NotesSyncState {
        var copy = self
        var here = Set<UUID>(), there = Set<String>()
        copy.links = links.filter { !here.contains($0.jot) && !there.contains($0.notes) && here.insert($0.jot).inserted
            && there.insert($0.notes).inserted }
        return copy
    }

    func save(to url: URL) {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(self).write(to: url, options: .atomic)
        } catch {
            NSLog("Jot: could not save the Apple Notes sync record: \(error.localizedDescription)")
        }
    }
}
