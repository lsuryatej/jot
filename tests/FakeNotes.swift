import Foundation

// A stand-in for Apple Notes, used by the tests and by the rehearsal of the
// live trial.

final class FakeClock: @unchecked Sendable {
    var seconds: Double = 1_800_000_000
}

/// Behaves as Notes is reported to: whole-second dates, attachments that only
/// show as a marker, and a body that comes back dressed differently.
final class FakeNotes: AppleNotesLibrary, @unchecked Sendable {
    struct Object: Equatable {
        enum Kind { case picture, file, tag }
        var id: String
        var kind: Kind
        /// Base64 for a picture, the words of a tag.
        var content: String
        var fromJot: Bool
    }

    struct Line: Equatable {
        var text: String
        var isList = false
        var isBold = false
    }

    struct Stored: Equatable {
        var lines: [Line]
        /// In the order their markers appear.
        var objects: [Object] = []
        var modified: Double
        var locked = false
        var shared = false

        var text: String { lines.map(\.text).joined(separator: "\n") }
    }

    let clock: FakeClock
    var notes: [String: Stored] = [:]
    var order: [String] = []
    var hasFolder = true
    var isShared = false
    var calls: [String] = []
    var writes = 0
    /// Notes that lost something Jot had not put there.
    var destroyed: [String] = []
    var beforeWrite: (() -> Void)?
    var afterWrite: ((String) -> Void)?
    /// Something Notes might do to text that nobody foresaw.
    var mangle: ((String) -> String)?
    var failsAfterWriting = false
    var isBusy = false
    var overlapped = false
    private var next = 0

    init(clock: FakeClock) { self.clock = clock }

    private func stamp() -> Double { clock.seconds.rounded(.down) * 1000 }

    private func newID() -> String {
        next += 1
        return "x-coredata://fake/ICNote/p\(next)"
    }

    @discardableResult
    func add(_ text: String, objects: [Object] = []) -> String {
        let id = newID()
        notes[id] = Stored(lines: text.components(separatedBy: "\n").map { Line(text: $0) }, objects: objects, modified: stamp())
        order.append(id)
        return id
    }

    func edit(_ id: String, _ change: (inout Stored) -> Void) {
        guard var note = notes[id] else { return }
        change(&note)
        note.modified = stamp()
        notes[id] = note
    }

    func setText(_ id: String, _ text: String) {
        edit(id) { $0.lines = text.components(separatedBy: "\n").map { Line(text: $0) } }
    }

    func delete(_ id: String) {
        notes[id] = nil
        order.removeAll { $0 == id }
    }

    private func body(of note: Stored) -> String {
        var objects = note.objects[...]
        return note.lines.enumerated().map { index, line in
            var html = AppleNotesSync.escape(line.text)
            while let range = html.range(of: "\u{FFFC}") {
                let object = objects.popFirst()
                html.replaceSubrange(range, with: object?.kind == .picture
                    ? "<img style=\"max-width: 100%;\" src=\"data:image/png;base64,\(object?.content ?? "")\"/>" : "<br>")
            }
            if html.isEmpty { html = "<br>" }
            if line.isList { return "<ul>\n<li>\(html)</li>\n</ul>\n" }
            if line.isBold { return "<div><b>\(html)</b></div>\n" }
            return index == 0 ? "<div><h1>\(html)</h1></div>\n" : "<div>\(html)</div>\n"
        }.joined()
    }

    /// As the real one gave it in the trial of 2026-12-24: the spaces that
    /// hold indentation read back as ordinary ones, and the text ends in a
    /// line break.
    private func plaintext(of note: Stored) -> String {
        note.text.replacingOccurrences(of: "\u{00A0}", with: " ") + "\n"
    }

    private func described(_ id: String) -> AppleNote? {
        guard let note = notes[id] else { return nil }
        return AppleNote(
            id: id, modified: note.modified, text: note.locked ? "" : plaintext(of: note), body: note.locked ? "" : body(of: note),
            locked: note.locked, shared: note.shared, attachments: note.locked ? nil : note.objects.filter { $0.kind != .tag }.map(\.id)
        )
    }

    private func parse(_ html: String, into note: inout Stored) {
        note.lines = []
        note.objects = []
        for piece in html.components(separatedBy: "</div>").dropLast() {
            var line = String(piece.dropFirst("<div>".count))
            if line.hasPrefix("<img src=\"data:image/png;base64,") {
                let content = line.dropFirst("<img src=\"data:image/png;base64,".count).dropLast(2)
                note.objects.append(Object(id: newID(), kind: .picture, content: String(content), fromJot: true))
                line = "\u{FFFC}"
            }
            if line == "<br>" { line = "" }
            // HTML collapses plain spaces and keeps the non-breaking ones.
            while line.contains("  ") { line = line.replacingOccurrences(of: "  ", with: " ") }
            line = line.trimmingCharacters(in: CharacterSet(charactersIn: " "))
            for (entity, plain) in [("&nbsp;", "\u{00A0}"), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&amp;", "&")] {
                line = line.replacingOccurrences(of: entity, with: plain)
            }
            note.lines.append(Line(text: mangle?(line) ?? line))
        }
    }

    private func call<T>(_ name: String, _ work: () throws -> T) async throws -> T {
        if isBusy { overlapped = true }
        isBusy = true
        calls.append(name)
        await Task.yield()
        defer { isBusy = false }
        return try work()
    }

    func folders(named name: String, knownID: String?) async throws -> [AppleNotesFolder] {
        try await call("folders") {
            guard hasFolder else { return [] }
            return [AppleNotesFolder(id: "folder", shared: isShared, notes: order.compactMap { id in
                notes[id].map { AppleNoteStub(id: id, modified: $0.modified, locked: $0.locked, shared: $0.shared) }
            })]
        }
    }

    func makeFolder(named name: String) async throws -> String {
        try await call("makeFolder") {
            hasFolder = true
            return "folder"
        }
    }

    func read(_ ids: [String]) async throws -> [AppleNote] {
        try await call("read") { ids.compactMap(described) }
    }

    func write(_ writes: [AppleNoteWrite], folderID: String) async throws -> [AppleNoteWriteResult] {
        try await call("write") {
            var results: [AppleNoteWriteResult] = []
            for write in writes {
                beforeWrite?()
                switch write {
                case .create(let html):
                    let id = newID()
                    var note = Stored(lines: [], modified: stamp())
                    parse(html, into: &note)
                    notes[id] = note
                    order.append(id)
                    self.writes += 1
                    afterWrite?(id)
                    results.append(.written(id: id, now: described(id)))
                case .update(let basis, let html):
                    guard described(basis.id) == basis, var note = notes[basis.id] else {
                        results.append(.moved)
                        continue
                    }
                    if note.lines.contains(where: { $0.isList || $0.isBold }) || note.objects.contains(where: { !$0.fromJot }) {
                        destroyed.append(basis.id)
                    }
                    parse(html, into: &note)
                    note.modified = stamp()
                    notes[basis.id] = note
                    self.writes += 1
                    afterWrite?(basis.id)
                    results.append(.written(id: basis.id, now: described(basis.id)))
                }
            }
            if failsAfterWriting { throw AppleNotesError(message: "timed out") }
            return results
        }
    }
}
