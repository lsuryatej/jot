import Foundation
import JavaScriptCore

// A trial of Apple Notes sync on throwaway notes. Run it with notes-trial.sh,
// which explains what it does. It uses Jot's own sync code on its own folder,
// and never touches a note it did not make.

setvbuf(stdout, nil, _IOLBF, 0)
let trialFolder = "Jot Sync Trial"
let rehearsing = CommandLine.arguments.contains("--rehearse")
let clock = FakeClock()
let fake = FakeNotes(clock: clock)
let library: AppleNotesLibrary = rehearsing ? fake : ScriptedAppleNotes()
var passed = 0, wrong = 0
/// Every note this run made. Nothing else is ever deleted.
var made = Set<String>()

func expect(_ condition: Bool, _ label: String, _ detail: @autoclosure () -> String = "") {
    if condition { passed += 1 } else { wrong += 1 }
    print(condition ? "  ok    \(label)" : "  LOOK  \(label)\n        \(detail())")
}

func pause(_ seconds: Double) async {
    if rehearsing { clock.seconds += seconds } else { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) }
}

/// Deletes the given notes, then the folder if that left it empty. Deleted
/// notes go to Recently Deleted in Notes, as they do by hand.
let cleanup = """
function clean(app, folderID, name, ids) {
    var folder = app.folders.byId(folderID);
    if (folder.name() !== name) { return "The folder has another name now; nothing was deleted."; }
    folder.notes.id().forEach(function (id) {
        if (ids.indexOf(id) >= 0) { app.delete(app.notes.byId(id)); }
    });
    var left = folder.notes.id().length;
    if (left > 0) { return left + " notes this trial did not make were left in the folder."; }
    app.delete(folder);
    return "clean";
}
"""

func clean(_ folderID: String, _ ids: Set<String>) throws -> String {
    let arguments = String(decoding: try JSONEncoder().encode([[folderID], [trialFolder], Array(ids)]), as: UTF8.self)
    let call = "var a = \(ScriptedAppleNotes.literal(arguments)); clean(APP, a[0][0], a[1][0], a[2]);"
    guard rehearsing else {
        return try ScriptedAppleNotes.run(
            cleanup + call.replacingOccurrences(of: "APP", with: "Application(\"com.apple.Notes\")"), timeout: 120
        ).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    // The rehearsal has one note too many, which must survive.
    let present = String(decoding: try JSONEncoder().encode(fake.order + ["somebody's"]), as: UTF8.self)
    let context = JSContext()!
    let answer = context.evaluateScript("""
    \(cleanup)
    var present = \(present), folderDeleted = false;
    var APP = {
        folders: {byId: function (id) { return {isFolder: true, name: function () { return "\(trialFolder)"; },
                                               notes: {id: function () { return present.slice(); }}}; }},
        notes: {byId: function (id) { return {id: id}; }},
        delete: function (x) { if (x.isFolder) { folderDeleted = true; } else { present.splice(present.indexOf(x.id), 1); } }
    };
    \(call)
    """)?.toString() ?? ""
    let survivors = context.evaluateScript("present.join()").toString() ?? ""
    print("  rehearsal: left behind [\(survivors)], folder deleted: \(context.evaluateScript("folderDeleted").toString() ?? "")")
    return answer
}

func trial() async throws {
    guard try await library.folders(named: trialFolder, knownID: nil).isEmpty || rehearsing else {
        print("There is already a \"\(trialFolder)\" folder in Notes, so this stopped without touching it.")
        print("If it is from an earlier run, delete it in Notes and start again.")
        return
    }
    let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("jot-notes-trial-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: scratch.appendingPathComponent("Attachments"), withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: scratch) }
    // One red pixel, so there is a real picture to send.
    let pixel = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8DwHwAFBQIAX8jx0gAAAABJRU5ErkJggg=="
    try Data(base64Encoded: pixel)!.write(to: scratch.appendingPathComponent("Attachments/pixel.png"))

    let folderID = try await library.makeFolder(named: trialFolder)
    print("Made the folder \"\(trialFolder)\".")

    final class Jot: @unchecked Sendable { var notes: [Note] = [] }
    let jot = Jot()
    let engine = AppleNotesSync(
        mappingURL: scratch.appendingPathComponent("apple-notes-map.json"), library: library, folderName: trialFolder,
        now: { rehearsing ? Date(timeIntervalSince1970: clock.seconds) : Date() }
    )
    func sync() async -> AppleNotesSync.Result {
        await pause(3)
        let result = await engine.sync(
            mode: .twoWay, attachmentsBase: scratch, notes: { jot.notes }, apply: { JotNotesEdit.apply($0, to: &jot.notes) }
        )
        if let problem = result.problem { print("  PROBLEM  \(problem)") }
        return result
    }
    func present() async throws -> [AppleNote] {
        let ids = try await library.folders(named: trialFolder, knownID: folderID).first { $0.id == folderID }?.notes.map(\.id) ?? []
        return try await library.read(ids)
    }
    func find(_ title: String) async throws -> AppleNote? {
        try await present().first { $0.text.hasPrefix(title) }
    }
    func show(_ note: AppleNote?) -> String {
        guard let note else { return "the note was not found" }
        return "text: \(note.text.debugDescription)\n        body: \(note.body.prefix(1200))\n        attachments: \(note.attachments ?? ["could not be listed"])"
    }
    func make(_ html: String) async throws {
        for case .written(let id, _) in try await library.write([.create(html: html)], folderID: folderID) { made.insert(id) }
    }
    /// Notes the sync made are recorded by reading the folder this run created.
    func remember() async throws { made.formUnion(try await present().map(\.id)) }

    do {
        print("\n1. Text there and back")
        let text = "# Trial text\n\n- [ ] milk\n- [x] eggs & \"ham\" <2>\n    - nested  twice\n\ttabbed\ncaf\u{E9} -- it's 5 > 4... \u{1F600}\n\n\nafter two blank lines\nhttps://example.com #word"
        jot.notes = [Note(text: text)]
        let first = await sync()
        try await remember()
        var there = try await find("# Trial text")
        expect(first.created == 1 && first.notices.isEmpty, "Notes keeps the text as Jot wrote it", show(there))
        if let there { expect(NotesGuard.refusal(for: there, written: NotesGuard.shape(of: there), ownImages: { [] }) == nil, "Jot may write to its own note", show(there)) }
        let second = await sync()
        expect(second.updated + second.pulled + second.created + second.conflicts == 0, "a second sync does nothing", "\(second)")
        jot.notes[0].text += "\nadded in Jot"
        let third = await sync()
        there = try await find("# Trial text")
        expect(third.updated == 1 && there?.text.contains("added in Jot") == true, "an edit in Jot goes over", "\(third)\n        \(show(there))")

        print("\n2. Edits made in Notes")
        if let there {
            // Typing a line in Notes leaves the others as they were, so they
            // go back with their spaces held, and without the last line break.
            var edited = there.text
            while edited.hasSuffix("\n") { edited.removeLast() }
            let html = AppleNotesSync.htmlBody(for: Note(text: edited + "\nadded in Notes"))
            _ = try await library.write([.update(basis: there, html: html)], folderID: folderID)
            let pull = await sync()
            expect(pull.pulled == 1 && jot.notes[0].text == text + "\nadded in Jot\nadded in Notes", "come back, and only the new line", "\(pull)\n        \(jot.notes[0].text.debugDescription)")
            let stale = try await library.write([.update(basis: there, html: "<div>must not appear</div>")], folderID: folderID)
            expect(stale == [.moved], "a write based on an old copy is refused", "\(stale)")
        }

        print("\n3. A picture")
        jot.notes.append(Note(text: "Trial picture\n![100](Attachments/pixel.png)\nbelow"))
        let picture = await sync()
        try await remember()
        var shown = try await find("Trial picture")
        expect(picture.created == 1 && picture.notices.isEmpty, "goes over", show(shown))
        jot.notes[jot.notes.count - 1].text += "\nmore"
        let again = await sync()
        shown = try await find("Trial picture")
        expect(again.updated == 1 && again.notices.isEmpty, "Jot recognises its own picture afterwards", "\(again)\n        \(show(shown))")

        print("\n4. A new note and a conflict")
        try await make("<div>Trial from Notes</div><div>one</div>")
        let added = await sync()
        expect(added.added == 1, "a note made in Notes arrives in Jot", "\(added)")
        if let index = jot.notes.firstIndex(where: { $0.text.hasPrefix("Trial from Notes") }), let theirs = try await find("Trial from Notes") {
            jot.notes[index].text = "Trial from Notes\nmine"
            _ = try await library.write([.update(basis: theirs, html: "<div>Trial from Notes</div><div>theirs</div>")], folderID: folderID)
            let both = await sync()
            try await remember()
            expect(both.conflicts == 1 && jot.notes[index].text.hasSuffix("theirs") && jot.notes[index + 1].text.hasSuffix("mine"), "both versions are kept", "\(both)")
        }

        // The stand-in only understands what Jot writes.
        if !rehearsing {
            print("\n5. What Notes reveals about things Jot must not touch")
            for (name, html) in [
                ("list", "<ul><li>a</li></ul>"), ("table", "<table><tr><td>a</td></tr></table>"),
                ("link", "<div><a href=\"https://example.com\">words</a></div>"), ("bold", "<div><b>words</b></div>"),
            ] {
                try await make("<div>Trial \(name)</div>\(html)")
                await pause(1)
                let note = try await find("Trial \(name)")
                let reason = note.flatMap { NotesGuard.refusal(for: $0, written: nil, ownImages: { [] }) }
                expect(reason != nil, "\(name): \(reason.map { "refused, \($0.rawValue)" } ?? "NOT DETECTED")", show(note))
            }
        }

        if !rehearsing {
            print("\n6. By hand, because scripts cannot make these. In Notes, in the folder \"\(trialFolder)\":")
            let steps = [
                ("checklist", "add a checklist with one ticked item"),
                ("hand link", "type \"click here\", select it and give it a link (Cmd+K)"),
                ("tag", "type #trial and a space"),
                ("file", "drag any small file in"),
                ("drawing", "add a drawing or sketch, from an iPhone if you like"),
            ]
            for (name, step) in steps {
                try await make("<div>Trial \(name)</div><div><br></div>")
                print("  Open \"Trial \(name)\" and \(step).")
            }
            print("  Leave out any you like. Then press Return here.")
            fflush(stdout)
            _ = readLine()
            await pause(2)
            for (name, _) in steps {
                let note = try await find("Trial \(name)")
                if let note, note.attachments == [], NotesText.lines(note.text).filter({ !$0.raw.isEmpty }).count < 2 {
                    print("  skipped  \(name): nothing was added")
                    continue
                }
                let reason = note.flatMap { NotesGuard.refusal(for: $0, written: nil, ownImages: { [] }) }
                expect(reason != nil, "\(name): \(reason.map { "refused, \($0.rawValue)" } ?? "NOT DETECTED")", show(note))
            }
        }
    } catch {
        wrong += 1
        print("  PROBLEM  \(error.localizedDescription)")
    }

    print("\nCleaning up: \(made.count) notes made by this trial.")
    let answer = try clean(folderID, made)
    print(answer == "clean" ? "The notes are in Recently Deleted and the folder is gone." : answer)
}

let finished = DispatchSemaphore(value: 0)
Task.detached {
    do { try await trial() } catch { print("Stopped: \(error.localizedDescription)\nIf a \"\(trialFolder)\" folder is left in Notes, delete it there.") }
    print("\n\(passed) as expected, \(wrong) to look at.")
    finished.signal()
}
finished.wait()
