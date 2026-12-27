import Foundation

/// A note as Notes describes it.
struct AppleNote: Codable, Equatable {
    var id: String
    /// Milliseconds since 1970. Notes only keeps whole seconds for scripts.
    var modified: Double
    var text: String
    var body: String
    var locked: Bool
    var shared: Bool
    /// Nil when Notes would not say.
    var attachments: [String]?
}

/// The part of a note that is cheap to ask for, for a whole folder at once.
struct AppleNoteStub: Codable, Equatable {
    var id: String
    var modified: Double
    var locked: Bool
    var shared: Bool
}

struct AppleNotesFolder: Codable, Equatable {
    var id: String
    var shared: Bool
    var notes: [AppleNoteStub]
}

enum AppleNoteWrite: Equatable {
    case create(html: String)
    /// `basis` is the note as it was when the decision was made. The write is
    /// dropped if the note is no longer exactly that.
    case update(basis: AppleNote, html: String)
}

enum AppleNoteWriteResult: Equatable {
    /// `now` is the note read straight back, nil if that failed.
    case written(id: String, now: AppleNote?)
    /// Changed, moved or deleted since it was read, so nothing was written.
    case moved
    case failed(String)
}

/// Apple Notes, or a stand-in for it in tests.
protocol AppleNotesLibrary: Sendable {
    /// Every folder with this name, and the one with `knownID` whatever it is
    /// called now. Most likely one first.
    func folders(named name: String, knownID: String?) async throws -> [AppleNotesFolder]
    func makeFolder(named name: String) async throws -> String
    /// Notes that cannot be read are left out.
    func read(_ ids: [String]) async throws -> [AppleNote]
    /// One result per write, in order.
    func write(_ writes: [AppleNoteWrite], folderID: String) async throws -> [AppleNoteWriteResult]
}

struct AppleNotesError: LocalizedError {
    var message: String
    var errorDescription: String? { message }
}

/// Runs one program, never for longer than it is given.
enum BoundedProcess {
    static func run(_ executable: String, _ arguments: [String], timeout: TimeInterval) throws -> String {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("jot-run-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        // Files, not pipes: a pipe fills at 64 KB and both sides then wait.
        func sink(_ name: String) throws -> (URL, FileHandle) {
            let url = directory.appendingPathComponent(name)
            FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
            return (url, try FileHandle(forWritingTo: url))
        }
        let (outURL, out) = try sink("out")
        let (errURL, err) = try sink("err")
        defer {
            try? out.close()
            try? err.close()
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = out
        process.standardError = err
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        try process.run()

        if finished.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            if finished.wait(timeout: .now() + 2) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
                finished.wait()
            }
            throw AppleNotesError(message: "Apple Notes did not answer in time.")
        }
        guard process.terminationStatus == 0 else {
            let message = (try? String(contentsOf: errURL, encoding: .utf8)) ?? ""
            throw AppleNotesError(message: message.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return try String(contentsOf: outURL, encoding: .utf8)
    }
}

/// Talks to Notes through JavaScript for Automation. JavaScript rather than
/// AppleScript because it answers in JSON, and because the same script can be
/// run in the tests against a made-up `Application`.
struct ScriptedAppleNotes: AppleNotesLibrary {
    /// Long enough to answer the permission prompt the first time.
    var timeout: TimeInterval = 120
    /// Replaced in tests, so everything but osascript itself is exercised.
    var execute: @Sendable (String, TimeInterval) throws -> String = { try ScriptedAppleNotes.run($0, timeout: $1) }

    private struct Request: Encodable {
        var op: String
        var name: String?
        var folder: String?
        var ids: [String]?
        var writes: [Write]?

        struct Write: Encodable {
            var html: String
            var basis: Basis?
        }

        /// What the note must still look like. The body goes as a length: the
        /// pictures in it can run to megabytes.
        struct Basis: Encodable {
            var id: String
            var modified: Double
            var text: String
            var bodyLength: Int
            var attachments: [String]?
        }
    }

    private struct Written: Decodable {
        var result: String
        var id: String?
        var now: AppleNote?
        var message: String?
    }

    func folders(named name: String, knownID: String?) async throws -> [AppleNotesFolder] {
        try await ask(Request(op: "folders", name: name, folder: knownID))
    }

    func makeFolder(named name: String) async throws -> String {
        try await ask(Request(op: "makeFolder", name: name))
    }

    func read(_ ids: [String]) async throws -> [AppleNote] {
        guard !ids.isEmpty else { return [] }
        return try await ask(Request(op: "read", ids: ids))
    }

    func write(_ writes: [AppleNoteWrite], folderID: String) async throws -> [AppleNoteWriteResult] {
        let request = Request(op: "write", folder: folderID, writes: writes.map { write in
            switch write {
            case .create(let html):
                return .init(html: html)
            case .update(let note, let html):
                return .init(html: html, basis: .init(
                    id: note.id, modified: note.modified, text: note.text,
                    bodyLength: note.body.utf16.count, attachments: note.attachments
                ))
            }
        })
        let answers: [Written] = try await ask(request)
        guard answers.count == writes.count else { throw AppleNotesError(message: "Apple Notes gave an unexpected answer.") }
        return answers.map { answer in
            switch (answer.result, answer.id.flatMap(AppleNotesSync.normalizeIdentifier)) {
            case ("written", let id?): return .written(id: id, now: answer.now)
            case ("moved", _): return .moved
            default: return .failed(answer.message ?? "Apple Notes did not say what went wrong.")
            }
        }
    }

    private func ask<Answer: Decodable>(_ request: Request) async throws -> Answer {
        let source = try Self.script(for: request)
        let (limit, execute) = (timeout, execute)
        // Off the actor's thread: this waits on another app.
        let output: String = try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(with: Swift.Result { try execute(source, limit) })
            }
        }
        return try JSONDecoder().decode(Answer.self, from: Data(output.utf8))
    }

    private static func script(for request: Request) throws -> String {
        let json = String(decoding: try JSONEncoder().encode(request), as: UTF8.self)
        return "\(handlers)\nJSON.stringify(handle(Application(\"com.apple.Notes\"), \(literal(json))));\n"
    }

    /// JSON is JavaScript apart from two line separators older engines reject.
    static func literal(_ json: String) -> String {
        json.replacingOccurrences(of: "\u{2028}", with: "\\u2028")
            .replacingOccurrences(of: "\u{2029}", with: "\\u2029")
    }

    /// From a file, since a script holding a picture is too long for an argument.
    static func run(_ source: String, timeout: TimeInterval) throws -> String {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("jot-sync-\(UUID().uuidString).js")
        FileManager.default.createFile(
            atPath: url.path, contents: Data(source.utf8), attributes: [.posixPermissions: 0o600]
        )
        defer { try? FileManager.default.removeItem(at: url) }
        return try BoundedProcess.run("/usr/bin/osascript", ["-l", "JavaScript", url.path], timeout: timeout)
    }

    static let handlers = #"""
    function handle(app, input) {
        if (input.op === "folders") { return listFolders(app, input); }
        if (input.op === "makeFolder") { return app.make({new: "folder", withProperties: {name: input.name}}).id(); }
        if (input.op === "read") { return readNotes(app, input.ids); }
        if (input.op === "write") {
            return input.writes.map(function (write) {
                try {
                    return writeNote(app, input.folder, write);
                } catch (error) {
                    return {result: "failed", message: String(error)};
                }
            });
        }
        throw new Error("unknown request");
    }

    function listFolders(app, input) {
        var ids = app.folders.id(), names = app.folders.name(), preferred = [];
        try { preferred = app.defaultAccount.folders.id(); } catch (error) {}
        var wanted = ids.filter(function (id, i) { return names[i] === input.name || id === input.folder; });
        function rank(id) { return id === input.folder ? 0 : preferred.indexOf(id) >= 0 ? 1 : 2; }
        wanted.sort(function (a, b) { return rank(a) - rank(b); });
        return wanted.map(function (id) { return describeFolder(app.folders.byId(id), id); });
    }

    // Each list is a separate question, so a note arriving in between would
    // pair one note's date with another's id. Ask again until they line up.
    function describeFolder(folder, id) {
        for (var attempt = 0; attempt < 5; attempt++) {
            var ids = folder.notes.id();
            var dates = folder.notes.modificationDate();
            var locked = folder.notes.passwordProtected();
            var shared = folder.notes.shared();
            if (ids.join("\n") !== folder.notes.id().join("\n")) { continue; }
            if (dates.length !== ids.length || locked.length !== ids.length || shared.length !== ids.length) { continue; }
            return {id: id, shared: folder.shared(), notes: ids.map(function (note, i) {
                return {id: note, modified: dates[i].getTime(), locked: locked[i], shared: shared[i]};
            })};
        }
        throw new Error("The folder in Apple Notes kept changing.");
    }

    function snapshot(note, id) {
        if (note.passwordProtected()) {
            return {id: id, modified: note.modificationDate().getTime(), text: "", body: "", locked: true,
                    shared: note.shared(), attachments: null};
        }
        for (var attempt = 0; attempt < 5; attempt++) {
            var modified = note.modificationDate().getTime(), text = note.plaintext(), attachments = null;
            try { attachments = note.attachments.id(); } catch (error) {}
            var result = {id: id, modified: modified, text: text, body: note.body(), locked: false,
                          shared: note.shared(), attachments: attachments};
            if (note.plaintext() === text && note.modificationDate().getTime() === modified) { return result; }
        }
        throw new Error("The note kept changing.");
    }

    function readNotes(app, ids) {
        var found = [];
        ids.forEach(function (id) {
            try { found.push(snapshot(app.notes.byId(id), id)); } catch (error) {}
        });
        return found;
    }

    function writeNote(app, folderID, write) {
        var folder = app.folders.byId(folderID), note, id;
        if (write.basis) {
            id = write.basis.id;
            if (folder.notes.id().indexOf(id) < 0) { return {result: "moved"}; }
            note = app.notes.byId(id);
            var now = snapshot(note, id), basis = write.basis;
            if (now.locked || now.shared || now.modified !== basis.modified || now.text !== basis.text
                || now.body.length !== basis.bodyLength
                || JSON.stringify(now.attachments) !== JSON.stringify(basis.attachments || null)) {
                return {result: "moved"};
            }
            note.body = write.html;
        } else {
            // No name: Notes takes the first line, and given both it writes
            // the title twice.
            note = app.make({new: "note", at: folder, withProperties: {body: write.html}});
            id = note.id();
        }
        var after = null;
        try { after = snapshot(note, id); } catch (error) {}
        return {result: "written", id: id, now: after};
    }
    """#
}
