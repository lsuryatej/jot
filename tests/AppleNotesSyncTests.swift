import Foundation
import JavaScriptCore

// Apple Notes sync against stand-ins. Nothing here talks to the real Notes:
// the rules run against `FakeNotes` (FakeNotes.swift), and the script runs in JavaScriptCore
// against a made-up `Application`.

// MARK: - Stand-ins

/// Jot's side, and the sync between them.
private final class Bench: @unchecked Sendable {
    let clock = FakeClock()
    let notes: FakeNotes
    let folder: URL
    var jot: [Note] = []
    var edits = 0
    var sync: AppleNotesSync!
    var beforeApply: (() -> Void)?

    var stateURL: URL { folder.appendingPathComponent("apple-notes-sync.json") }
    var mapURL: URL { folder.appendingPathComponent("apple-notes-map.json") }

    init() {
        notes = FakeNotes(clock: clock)
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("JotNotesSync-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        relaunch()
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    func relaunch() {
        let clock = clock
        sync = AppleNotesSync(mappingURL: mapURL, library: notes, now: { Date(timeIntervalSince1970: clock.seconds) })
    }

    @discardableResult
    func run(_ mode: AppleNotesSync.Mode = .twoWay, wait seconds: Double = 10) -> AppleNotesSync.Result {
        clock.seconds += seconds
        return finish { await self.start(mode) }
    }

    func start(_ mode: AppleNotesSync.Mode = .twoWay) async -> AppleNotesSync.Result {
        await sync.sync(mode: mode, attachmentsBase: folder, notes: { self.jot }, apply: { edits in
            self.beforeApply?()
            self.edits += edits.count
            return JotNotesEdit.apply(edits, to: &self.jot)
        })
    }

    var state: NotesSyncState { NotesSyncState.load(from: stateURL, oldMapping: mapURL) }
    var only: String { notes.order[0] }
    var there: [String] { notes.order.compactMap { notes.notes[$0]?.text } }
}

private final class Box<T>: @unchecked Sendable {
    var value: T?
}

/// The suite is synchronous; nothing here needs the main thread.
private func finish<T>(_ work: @escaping @Sendable () async -> T) -> T {
    let done = DispatchSemaphore(value: 0)
    let box = Box<T>()
    Task.detached {
        box.value = await work()
        done.signal()
    }
    done.wait()
    return box.value!
}

private struct Dice: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func chance(_ percent: Int) -> Bool { Int.random(in: 0..<100, using: &self) < percent }
}

// MARK: - Checks

func runAppleNotesSyncTests() {
    decisionChecks()
    textChecks()
    guardChecks()
    syncChecks()
    stateChecks()
    scriptChecks()
    randomChecks()
}

private func decisionChecks() {
    func decide(_ agreed: String?, _ jot: String?, _ notes: String?, twoWay: Bool = true, held: String? = nil) -> NotesSyncAction {
        NotesSyncEngine.decide(
            linked: true, agreed: agreed.map { NotesAgreement(jot: $0, notes: $0) }, held: held,
            jot: jot, notes: notes, twoWay: twoWay
        )
    }
    func unlinked(_ jot: String?, _ notes: String?, twoWay: Bool = true) -> NotesSyncAction {
        NotesSyncEngine.decide(linked: false, agreed: nil, jot: jot, notes: notes, twoWay: twoWay)
    }

    suite("Apple Notes: what to do with a linked note") {
        equal(decide("a", "a", "a"), .nothing, "nobody changed it")
        equal(decide("a", "b", "a"), .push, "changed in Jot")
        equal(decide("a", "a", "b"), .pull, "changed in Notes")
        equal(decide("a", "b", "c"), .conflict, "changed in both")
        equal(decide("a", "b", "b"), .agree, "the same change in both")
        equal(decide("a", "", "a"), .nothing, "emptied in Jot does not empty Notes")
        equal(decide("a", "a", ""), .nothing, "emptied in Notes does not empty Jot")
        equal(decide("a", "", "b"), .pull, "emptied here, edited there")
        equal(decide("a", "b", ""), .push, "emptied there, edited here")
        equal(decide("a", nil, "a"), .unlinkHere, "deleted in Jot")
        equal(decide("a", "b", nil), .unlinkThere, "deleted in Notes")
        equal(decide("a", nil, nil), .forget, "deleted in both")
    }

    suite("Apple Notes: links from 1.7 presume neither side is right") {
        equal(decide(nil, "a", "a"), .agree, "the same text")
        equal(decide(nil, "a", "b"), .conflict, "different text keeps both")
        equal(decide(nil, "a\n  b  c", "a\nb c"), .push, "spaces 1.7 lost are put back")
        equal(decide(nil, "# a\nb", "a\n# a\nb"), .push, "so is a title it wrote twice")
        equal(decide(nil, "", "b"), .pull, "a blank Jot note has nothing to lose")
    }

    suite("Apple Notes: one way never writes over an edit") {
        equal(decide("a", "b", "a", twoWay: false), .push, "still pushes")
        equal(decide("a", "b", "c", twoWay: false), .leaveEdited, "leaves an edited note alone")
        equal(decide("a", "a", "c", twoWay: false), .nothing, "and does not read it back")
        equal(decide(nil, "a", "b", twoWay: false), .leaveEdited, "a 1.7 link that differs is left alone")
        equal(unlinked(nil, "a", twoWay: false), .nothing, "notes made over there stay there")
    }

    suite("Apple Notes: unlinked notes") {
        equal(unlinked("a", nil), .createThere, "new in Jot")
        equal(unlinked(nil, "a"), .createHere, "new in Notes")
        equal(unlinked(" \n", nil), .nothing, "a blank note is not sent")
        equal(unlinked(nil, "\u{FFFC}\n"), .nothing, "nor is one with only a picture brought back")
    }

    suite("Apple Notes: a write that did not stick") {
        equal(decide("a", "a", "A!", held: "A!"), .nothing, "is not tried again")
        equal(decide("a", "b", "A!", held: "A!"), .nothing, "even after another edit here")
        equal(decide("a", "a", "c", held: "A!"), .conflict, "an edit over there keeps both")
        equal(decide("a", "a", "a", held: "A!"), .agree, "and matching text ends it")
    }
}

private func textChecks() {
    suite("Apple Notes: noise is not an edit") {
        check(NotesText.same(jot: "a\nb", notes: "a\r\nb\n\n"), "line endings and trailing blank lines")
        check(NotesText.same(jot: "\n\na\n\nb  ", notes: "a\n\nb"), "leading blank lines and trailing spaces")
        check(NotesText.same(jot: "  a\tb", notes: "\u{A0}\u{A0}a\u{A0}\u{A0}\u{A0} b"), "non-breaking spaces and tabs")
        check(NotesText.same(jot: "\"it's\" -- so...", notes: "\u{201C}it\u{2019}s\u{201D} \u{2014} so\u{2026}"), "smart punctuation")
        check(NotesText.same(jot: "caf\u{E9}", notes: "cafe\u{301}"), "composed and decomposed accents")
        check(NotesText.same(jot: "a\n![320](Attachments/x.png)\nb", notes: "a\n\u{FFFC}\nb"), "a picture and its marker")
        check(NotesText.same(jot: "a\n![320](Attachments/x.png)\nb", notes: "a\n\nb"), "a picture read back as an empty line")
        check(!NotesText.same(jot: "a\nb", notes: "a\n\nb"), "a blank line in the middle does count")
        check(!NotesText.same(jot: "a &amp; b", notes: "a & b"), "so does a typed entity")
        check(NotesText.jotKey("![100](Attachments/x.png)") == NotesText.jotKey("![200](Attachments/x.png)"), "resizing a picture is not an edit")
        check(NotesText.jotKey("a") != NotesText.jotKey("a\n![100](Attachments/x.png)"), "adding one is")
    }

    func merged(_ jot: String, _ notes: String, foreign: Bool = false) -> String {
        NotesText.merge(jot: jot, notes: notes, foreignObjects: foreign).text
    }
    let picture = "![320](Attachments/x.png)"

    suite("Apple Notes: pulling keeps Jot's own characters") {
        equal(merged("\n\u{201C}a\u{201D}\t\n  b \nc\n\n", "\"a\"\n\u{A0}\u{A0}b\nC"), "\n\u{201C}a\u{201D}\t\n  b \nC\n\n", "only the edited line changes")
        equal(merged("a\r\nb", "a\nb\nc"), "a\r\nb\nc", "line endings too")
        equal(merged("a", "a\n\u{A0}\u{A0}- b"), "a\n  - b", "HTML's spaces become plain ones")
        equal(merged("", "a\nb"), "a\nb", "a new note")
        equal(merged("a\nb\nc", "c\na"), "c\na", "moved lines")
    }

    suite("Apple Notes: pulling never drops a picture") {
        equal(merged("a\n\(picture)\nb", "a\n\u{FFFC}\nb\nc"), "a\n\(picture)\nb\nc", "with its marker")
        equal(merged("a\n\(picture)\nb", "a\n\nb\nc"), "a\n\(picture)\nb\nc", "read back as an empty line")
        equal(merged("a\n\(picture)\nb", "a\nb\nc"), "a\n\(picture)\nb\nc", "deleted over there")
        equal(merged("a\n\(picture)\nb", "A\n\u{FFFC}\nb"), "A\n\(picture)\nb", "stays under an edited line")
        equal(merged("\(picture)\n", "\u{FFFC}\na"), "\(picture)\na\n", "a note of only pictures")
        equal(merged("a\n\(picture)", "z"), "z\n\(picture)", "with everything else rewritten")
    }

    suite("Apple Notes: tags it cannot read") {
        equal(merged("tea 4.50 #food\nb", "tea 4.50 \u{FFFC}\nb\nc", foreign: true), "tea 4.50 #food\nb\nc", "a typed tag keeps Jot's words")
        equal(merged("a\n#food #home", "a\n\u{FFFC} \u{FFFC}\nb", foreign: true), "a\n#food #home\nb", "also alone on a line")
        let lost = NotesText.merge(jot: "tea #food", notes: "coffee \u{FFFC}", foreignObjects: true)
        equal(lost.text, "coffee [in Apple Notes]", "anything else is marked")
        check(lost.losesText, "and Jot's line is worth a copy")
        equal(merged("coffee [in Apple Notes]\na", "coffee \u{FFFC}\nb", foreign: true), "coffee [in Apple Notes]\nb", "the mark matches itself next time")
    }
}

private func guardChecks() {
    func refusal(_ body: String, text: String = "t", attachments: [String]? = [], shape: NotesShape? = nil, own: Set<String> = []) -> NotesRefusal? {
        NotesGuard.refusal(
            for: AppleNote(id: "n", modified: 0, text: text, body: body, locked: false, shared: false, attachments: attachments),
            written: shape, ownImages: { own }
        )
    }
    let picture = "<div><h1>t</h1></div>\n<div><img src=\"data:image/png;base64,QUJD\"></div>"

    suite("Apple Notes: what Jot may write over") {
        equal(refusal("<div>t</div><div><br></div><div>a &lt; b</div>"), nil, "plain lines")
        equal(refusal("<div><b><span style=\"font-size: 24px\">t</span></b></div>\n<div>a</div>"), nil, "the title Notes styles itself")
        equal(refusal("<div>t</div><ul><li>a</li></ul>"), .list, "a list, which may be a checklist")
        equal(refusal("<div>t</div><div><a href=\"x\">a</a></div>"), .link, "a link")
        equal(refusal("<div>t</div><object><table></table></object>"), .table, "a table")
        equal(refusal("<div>t</div><div><b>a</b></div>"), .formatting, "bold text")
        equal(refusal("<div>t</div><div><u>a</u></div>"), .formatting, "underlining, which is how a link can look")
        equal(refusal("<div>t</div><blink>a</blink>"), .formatting, "markup nobody has heard of")
        equal(refusal("<div>t</div><!-- a -->"), .unreadable, "HTML it cannot follow")
        equal(refusal("<div>t</div>", attachments: nil), .unreadable, "attachments it could not list")
        equal(refusal("<div>t</div><div><br></div>", attachments: ["f"]), .attachment, "a file, which only shows as a line break")
        equal(refusal("<div>t</div>", text: "t \u{FFFC}"), .tag, "a tag")
        equal(refusal(picture, attachments: ["p"]), .attachment, "somebody's picture")
        equal(refusal(picture), .attachment, "even if it is not listed as an attachment")

        var note = AppleNote(id: "n", modified: 0, text: "t", body: "", locked: true, shared: false, attachments: [])
        equal(NotesGuard.refusal(for: note, written: nil, ownImages: { [] }), .locked, "a locked note")
        note.locked = false
        note.shared = true
        equal(NotesGuard.refusal(for: note, written: nil, ownImages: { [] }), .shared, "a shared note")
    }

    suite("Apple Notes: Jot's own pictures") {
        let written = AppleNote(id: "n", modified: 0, text: "t\n\u{FFFC}", body: picture, locked: false, shared: false, attachments: ["p"])
        let shape = NotesGuard.shape(of: written)
        equal(refusal(picture, text: "t\n\u{FFFC}", attachments: ["p"], shape: shape), nil, "are recognised")
        equal(refusal(picture, text: "t\n\u{FFFC}", attachments: ["q"], shape: shape), .attachment, "a different one is not")
        equal(refusal(picture, text: "t\n\u{FFFC}", attachments: ["p", "q"], shape: shape), .attachment, "nor one more")
        equal(refusal("<div>t</div>", text: "t \u{FFFC}", shape: shape), .tag, "deleting a picture makes no room for a tag")
        equal(refusal(picture, text: "t\n\u{FFFC}", attachments: ["p"], own: ["QUJD"]), nil, "1.7's are proven by their bytes")
        equal(refusal(picture, text: "t\n\u{FFFC}", attachments: ["p"], own: ["REVG"]), .attachment, "other bytes are not")
    }
}

private func syncChecks() {
    suite("Apple Notes: edits travel both ways") {
        let bench = Bench()
        let text = "# Shopping\n\n  - [ ] milk & \"eggs\" <2>\n\ttab"
        bench.jot = [Note(text: text)]
        let first = bench.run()
        equal(first.created, 1, "made over there")
        check(NotesText.same(jot: text, notes: bench.there[0]), "with the same words")
        equal(first.notices, [], "and no complaint")
        var again = bench.run()
        check(again.created + again.updated + again.pulled + again.added == 0, "a second sync does nothing")

        bench.notes.edit(bench.only) { $0.lines.append(.init(text: "bread")) }
        equal(bench.run().pulled, 1, "an edit over there comes back")
        equal(bench.jot[0].text, text + "\nbread", "without the noise")

        bench.jot[0].text += "\njam"
        equal(bench.run().updated, 1, "and an edit here goes over")
        check(NotesText.same(jot: bench.jot[0].text, notes: bench.there[0]), "both match")
        bench.notes.calls = []
        again = bench.run()
        equal(bench.notes.calls, ["folders", "read"], "one more look, as the date was fresh")
        bench.notes.calls = []
        bench.run()
        equal(bench.notes.calls, ["folders"], "then a quiet sync asks once and reads nothing")
    }

    suite("Apple Notes: both sides changed") {
        let bench = Bench()
        bench.jot = [Note(text: "Plan\nold"), Note(text: "other")]
        bench.run()
        bench.jot[0].text = "Plan\nmine"
        bench.notes.setText(bench.only, "Plan\ntheirs")
        equal(bench.run().conflicts, 1, "is a conflict")
        equal(bench.jot.count, 3, "kept as another note")
        equal(bench.jot[0].text, "Plan\ntheirs", "the note takes what Notes has")
        check(bench.jot[1].text.hasPrefix("Conflict: Plan, 20"), "the copy says what it is, right below")
        check(bench.jot[1].text.hasSuffix("\n\nPlan\nmine"), "with Jot's text untouched")
        let after = bench.run()
        check(after.created + after.updated + after.pulled + after.conflicts == 0, "and it settles")
        equal(bench.notes.order.count, 3, "with the copy in Notes too")
    }

    suite("Apple Notes: deleting never crosses over") {
        let bench = Bench()
        bench.jot = [Note(text: "one"), Note(text: "two")]
        bench.run()
        let removed = bench.jot.removeFirst()
        for _ in 0..<3 { bench.run() }
        equal(bench.there, ["one", "two"], "deleted in Jot stays in Notes")
        equal(bench.jot.map(\.text), ["two"], "and does not come back")
        check(!bench.state.links.contains { $0.agreed?.jot == "one" }, "its text is not kept in the record")
        bench.jot.append(removed)
        bench.run()
        equal(bench.notes.order.count, 2, "restoring it picks the old note up again")

        bench.notes.delete(bench.notes.order[1])
        for _ in 0..<3 { bench.run() }
        equal(bench.jot.count, 2, "deleted in Notes stays in Jot")
        bench.jot[0].text = "two, edited"
        bench.run()
        equal(bench.there, ["one"], "and is not made again, even after an edit")
    }

    suite("Apple Notes: the same notes under new ids") {
        for mode in [AppleNotesSync.Mode.pushOnly, .twoWay] {
            // iCloud Notes set up again: every note is back, none by its old id.
            func renew(_ bench: Bench) {
                let texts = bench.there
                for id in bench.notes.order { bench.notes.delete(id) }
                for text in texts { bench.notes.add(text) }
            }
            for noticedFirst in [true, false] {
                let bench = Bench()
                bench.jot = [Note(text: "one"), Note(text: "two"), Note(text: "two")]
                bench.run(mode)
                if noticedFirst {
                    // A sync runs before the notes have come down again.
                    let kept = bench.notes.notes, order = bench.notes.order
                    for id in order { bench.notes.delete(id) }
                    bench.run(mode)
                    (bench.notes.notes, bench.notes.order) = (kept, order)
                }
                renew(bench)
                bench.jot[0].text = "one, edited"
                let result = bench.run(mode)
                equal(bench.there, ["one, edited", "two", "two"], "\(mode), \(noticedFirst): an edit still goes over")
                equal([result.created, result.updated, result.added], [0, 1, 0], "\(mode), \(noticedFirst): and nothing is doubled")
                equal(result.notices, [], "\(mode), \(noticedFirst): with nothing to report")
                bench.relaunch()
                bench.jot[1].text = "two, edited"
                equal(bench.run(mode).updated, 1, "\(mode), \(noticedFirst): the next one too")
            }
        }
    }

    suite("Apple Notes: an edit to a note deleted over there") {
        let bench = Bench()
        bench.jot = [Note(text: "one"), Note(text: "two")]
        bench.run(.pushOnly)
        bench.notes.delete(bench.only)
        equal(bench.run(.pushOnly).notices, [], "deleting it is no news")
        bench.jot[0].text = "one, edited"
        equal(bench.run(.pushOnly).notices, [.init(title: "one, edited", reason: .deleted)], "an edit that stays behind is")
        equal(bench.run(.pushOnly).notices, [], "once")
        bench.notes.add("something of the user's own")
        bench.run(.pushOnly)
        equal(bench.there, ["two", "something of the user's own"], "and no other note is taken for it")
    }

    suite("Apple Notes: a note it must not write to") {
        let bench = Bench()
        bench.jot = [Note(text: "list")]
        bench.run()
        bench.notes.edit(bench.only) { $0.lines.append(.init(text: "ticked", isList: true)) }
        equal(bench.run().pulled, 1, "can still be read")
        bench.jot[0].text += "\nmore"
        equal(bench.run().notices, [.init(title: "list", reason: .list)], "is reported")
        equal(bench.run().notices, [], "once")
        bench.relaunch()
        equal(bench.run().notices, [], "even after a relaunch")
        check(bench.notes.notes[bench.only]!.lines.contains { $0.isList }, "and keeps its list")
        bench.notes.setText(bench.only, "list\nticked")
        equal(bench.run().updated, 1, "once the list is gone Jot writes again")
    }

    suite("Apple Notes: a shared folder") {
        let bench = Bench()
        bench.jot = [Note(text: "one")]
        bench.run()
        bench.notes.isShared = true
        bench.jot[0].text = "one, edited"
        bench.jot.append(Note(text: "private"))
        equal(bench.run().notices.map(\.reason), [.shared, .shared], "is reported, for the note and the folder")
        equal(bench.run().notices, [], "once")
        equal(bench.there, ["one"], "and nothing is written into it")
        bench.notes.setText(bench.only, "one, there")
        bench.run()
        equal(bench.jot[0].text, "one, there", "but edits still come back")
    }

    suite("Apple Notes: no folder yet") {
        let bench = Bench()
        bench.notes.hasFolder = false
        bench.run()
        equal(bench.notes.calls, ["folders"], "nothing to send makes no folder")
        bench.jot = [Note(text: "one")]
        bench.run()
        equal(bench.there, ["one"], "the first note makes it")
        bench.notes.hasFolder = false
        bench.run()
        equal(bench.jot.count, 1, "a folder that vanishes takes nothing with it")
        equal(bench.notes.writes, 1, "and its notes are not made again")
        bench.notes.hasFolder = true
        bench.jot[0].text = "one more"
        equal(bench.run().updated, 1, "when it returns the links still hold")
    }

    suite("Apple Notes: a tag made from typed text") {
        let bench = Bench()
        bench.jot = [Note(text: "tea #food\nb")]
        bench.run()
        bench.notes.edit(bench.only) {
            $0.lines[0].text = "tea \u{FFFC}"
            $0.objects = [.init(id: "tag", kind: .tag, content: "#food", fromJot: false)]
        }
        bench.run()
        equal(bench.jot.map(\.text), ["tea #food\nb"], "changes nothing in Jot")
        bench.jot[0].text += "\nc"
        equal(bench.run().notices.first?.reason, .tag, "and is protected over there")
        equal(bench.notes.destroyed, [], "nothing was destroyed")
    }

    suite("Apple Notes: pictures") {
        let bench = Bench()
        try? FileManager.default.createDirectory(at: bench.folder.appendingPathComponent("Attachments"), withIntermediateDirectories: true)
        try? Data("ABC".utf8).write(to: bench.folder.appendingPathComponent("Attachments/x.png"))
        let picture = "![320](Attachments/x.png)"
        bench.jot = [Note(text: "a\n\(picture)\nb")]
        bench.run()
        equal(bench.notes.notes[bench.only]?.objects.count, 1, "go over as pictures")
        bench.notes.edit(bench.only) { $0.lines.append(.init(text: "c")) }
        bench.run()
        equal(bench.jot[0].text, "a\n\(picture)\nb\nc", "and survive a pull")
        bench.jot[0].text += "\nd"
        equal(bench.run().updated, 1, "Jot may replace its own")
        try? FileManager.default.removeItem(at: bench.stateURL)
        bench.relaunch()
        bench.jot[0].text += "\ne"
        bench.run()
        equal(bench.notes.order.count, 2, "with the record lost, differing notes are both kept")
    }

    suite("Apple Notes: one-way mode") {
        let bench = Bench()
        bench.jot = [Note(text: "one")]
        bench.run(.pushOnly)
        bench.notes.setText(bench.only, "one\nadded in Notes")
        let quiet = bench.run(.pushOnly)
        equal(quiet.updated + quiet.notices.count, 0, "an edit over there is left alone")
        bench.jot[0].text = "one\nadded in Jot"
        equal(bench.run(.pushOnly).notices, [.init(title: "one", reason: .edited)], "and reported once Jot wants to write")
        equal(bench.there, ["one\nadded in Notes"], "never written over, which 1.7 did")
        equal(bench.edits, 0, "nothing comes back")
        equal(bench.run(.twoWay).conflicts, 1, "turning two-way on finds the edit")
    }

    suite("Apple Notes: something moved while it was looking") {
        let bench = Bench()
        bench.jot = [Note(text: "one")]
        bench.run()
        bench.jot[0].text = "one, here"
        bench.notes.beforeWrite = { [notes = bench.notes] in notes.setText(notes.order[0], "one, there") }
        equal(bench.run().postponed, 1, "an edit in Notes just before a write stops it")
        bench.notes.beforeWrite = nil
        equal(bench.there, ["one, there"], "and survives")
        equal(bench.run().conflicts, 1, "the next sync sorts it out")

        bench.notes.setText(bench.only, "again, there")
        bench.beforeApply = { [unowned bench] in bench.jot[0].text = "typed meanwhile" }
        equal(bench.run().postponed, 1, "typing in Jot stops a pull")
        bench.beforeApply = nil
        equal(bench.jot[0].text, "typed meanwhile", "and survives too")
    }

    suite("Apple Notes: an edit within the same second") {
        let bench = Bench()
        bench.jot = [Note(text: "one")]
        bench.run()
        bench.notes.setText(bench.only, "one, quickly")
        equal(bench.run(wait: 0).pulled, 1, "is not hidden by an unchanged date")
    }

    suite("Apple Notes: text it will not store as written") {
        let bench = Bench()
        bench.notes.mangle = { $0.replacingOccurrences(of: "=>", with: "") }
        bench.jot = [Note(text: "a => b")]
        equal(bench.run().notices.first?.reason, .notStored, "is reported")
        for _ in 0..<3 { bench.run() }
        equal(bench.jot.map(\.text), ["a => b"], "never mangles Jot's copy")
        equal(bench.notes.writes, 1, "and is not tried over and over")
    }

    suite("Apple Notes: cut off half way") {
        let bench = Bench()
        bench.jot = [Note(text: "one"), Note(text: "two")]
        bench.notes.failsAfterWriting = true
        let broken = bench.run()
        equal(broken.failed, 2, "a timeout counts as failure")
        check(broken.problem != nil, "and says so")
        bench.notes.failsAfterWriting = false
        bench.run()
        equal(bench.notes.order.count, 2, "what did arrive is recognised, not made twice")
    }

    suite("Apple Notes: every Jot id changed") {
        let bench = Bench()
        bench.jot = [Note(text: "one"), Note(text: "two")]
        bench.run()
        bench.jot = bench.jot.map { Note(text: $0.text) }
        bench.run()
        equal(bench.notes.order.count, 2, "notes are paired up by their words")
        equal(bench.jot.count, 2, "on both sides")
    }

    suite("Apple Notes: two syncs at once") {
        let bench = Bench()
        bench.jot = [Note(text: "one")]
        bench.run()
        bench.notes.setText(bench.only, "one, there")
        bench.clock.seconds += 10
        _ = finish {
            async let a = bench.start()
            async let b = bench.start()
            async let c = bench.start()
            return await [a, b, c].count
        }
        check(!bench.notes.overlapped, "take turns")
        equal(bench.jot.map(\.text), ["one, there"], "and the later ones see what the first pulled")
        equal(bench.there, ["one, there"], "rather than undoing it")
    }

    suite("Apple Notes: many notes at once") {
        let bench = Bench()
        bench.jot = (0..<120).map { Note(text: "note \($0)") }
        bench.run()
        equal(bench.notes.order.count, 120, "all arrive")
        equal(bench.notes.calls.filter { $0 == "write" }.count, 6, "in a few batches")
        bench.run()
        bench.notes.calls = []
        bench.notes.setText(bench.only, "changed")
        bench.run()
        equal(bench.notes.calls, ["folders", "read"], "one change costs two questions")
    }
}

private func stateChecks() {
    suite("Apple Notes: moving on from 1.7") {
        let bench = Bench()
        bench.jot = [Note(text: "same"), Note(text: "mine"), Note(text: "nested\n    - deep")]
        let ids = [bench.notes.add("same"), bench.notes.add("theirs"), bench.notes.add("nested\n- deep")]
        let map = Dictionary(uniqueKeysWithValues: zip(bench.jot.map(\.id.uuidString), ids.map { $0 + "\n" }))
        let data = try! JSONEncoder().encode(map)
        try! data.write(to: bench.mapURL)
        bench.relaunch()
        let result = bench.run()
        equal(result.conflicts, 1, "only the note that really differs is a conflict")
        equal(bench.jot.count, 4, "and both versions are here")
        equal(result.updated, 1, "lost indentation is repaired")
        equal(try? Data(contentsOf: bench.mapURL), data, "the old file is left for 1.7")
    }

    suite("Apple Notes: a lost or damaged record") {
        for damage in ["", "{\"version\":1,\"links\":", "[]"] {
            let bench = Bench()
            bench.jot = [Note(text: "same"), Note(text: "mine")]
            bench.run()
            bench.notes.setText(bench.notes.order[1], "theirs")
            try! Data(damage.utf8).write(to: bench.stateURL)
            bench.relaunch()
            bench.run()
            equal(Set(bench.jot.map(\.text)), ["same", "mine", "theirs"], "Jot has both versions")
            equal(Set(bench.there), ["same", "mine", "theirs"], "and so has Notes")
        }
        let bench = Bench()
        bench.jot = [Note(text: "one"), Note(text: "two")]
        bench.run()
        let json = try! String(contentsOf: bench.stateURL, encoding: .utf8)
        let broken = json.replacingOccurrences(of: bench.jot[0].id.uuidString, with: "nonsense")
        try! Data(broken.utf8).write(to: bench.stateURL)
        equal(bench.state.links.map(\.jot), [bench.jot[1].id], "one bad entry costs one entry")
    }
}

private func scriptChecks() {
    suite("Apple Notes: the script, against a made-up Notes") {
        guard let context = JSContext() else { return check(false, "JavaScriptCore starts") }
        context.evaluateScript(ScriptedAppleNotes.handlers)
        context.evaluateScript(#"""
        function make(id, body) {
            var n = {date: 1000, html: body, lock: false};
            var note = {
                id: function () { return id; },
                modificationDate: function () { return new Date(n.date); },
                plaintext: function () { return n.html.replace(/<[^>]*>/g, ""); },
                passwordProtected: function () { return n.lock; },
                shared: function () { return false; },
                attachments: {id: function () { return []; }},
                raw: n
            };
            Object.defineProperty(note, "body", {
                get: function () { return function () { return n.html; }; },
                set: function (v) { n.html = v; n.date += 1000; }
            });
            return note;
        }
        function list(items) {
            var l = {items: items, byId: function (id) {
                var found = items.filter(function (i) { return i.id() === id; })[0];
                if (!found) { throw new Error("missing"); }
                return found;
            }};
            ["id", "name", "modificationDate", "passwordProtected", "shared"].forEach(function (p) {
                l[p] = function () { return items.map(function (i) { return i[p](); }); };
            });
            return l;
        }
        function folder(id, name, notes) {
            return {id: function () { return id; }, name: function () { return name; },
                    shared: function () { return false; }, notes: list(notes)};
        }
        var a = make("n1", "<div>one</div>"), b = make("n2", "<div>two</div>");
        var jot = folder("f1", "Jot", [a, b]), other = folder("f2", "Other", []), second = folder("f3", "Jot", []);
        var app = {
            folders: list([second, other, jot]), notes: list([a, b]),
            defaultAccount: {folders: list([jot, other])},
            make: function (what) {
                if (what.new === "folder") { return folder("f9", what.withProperties.name, []); }
                var note = make("n9", what.withProperties.body);
                what.at.notes.items.push(note); app.notes.items.push(note);
                return note;
            }
        };
        function ask(json) { return JSON.stringify(handle(app, JSON.parse(json))); }
        """#)
        func ask(_ json: String) -> String { context.objectForKeyedSubscript("ask").call(withArguments: [json])?.toString() ?? "" }
        func decode<T: Decodable>(_ type: T.Type, _ json: String) -> T? { try? JSONDecoder().decode(type, from: Data(json.utf8)) }

        let folders = decode([AppleNotesFolder].self, ask(#"{"op":"folders","name":"Jot"}"#))
        equal(folders?.map(\.id), ["f1", "f3"], "finds the Jot folders, the default account's first")
        equal(folders?.first?.notes.first, AppleNoteStub(id: "n1", modified: 1000, locked: false, shared: false), "with each note's date")
        let read = decode([AppleNote].self, ask(#"{"op":"read","ids":["n1","gone"]}"#))
        equal(read?.map(\.text), ["one"], "reads what is there and skips what is not")

        func write(_ basis: String) -> String {
            ask("{\"op\":\"write\",\"folder\":\"f1\",\"writes\":[{\"html\":\"<div>new</div>\",\"basis\":\(basis)}]}")
        }
        check(write(#"{"id":"n1","modified":999,"text":"one","bodyLength":14,"attachments":[]}"#).contains("moved"), "a different date stops a write")
        check(write(#"{"id":"n1","modified":1000,"text":"One","bodyLength":14,"attachments":[]}"#).contains("moved"), "so does different text")
        check(write(#"{"id":"n1","modified":1000,"text":"one","bodyLength":15,"attachments":[]}"#).contains("moved"), "or different markup")
        check(write(#"{"id":"n1","modified":1000,"text":"one","bodyLength":14,"attachments":["x"]}"#).contains("moved"), "or attachments")
        check(write(#"{"id":"n7","modified":1000,"text":"one","bodyLength":14,"attachments":[]}"#).contains("moved"), "or having left the folder")
        equal(context.evaluateScript("a.raw.html").toString(), "<div>one</div>", "and nothing was written")
        check(write(#"{"id":"n1","modified":1000,"text":"one","bodyLength":14,"attachments":[]}"#).contains("\"written\""), "an unchanged note is written")
        equal(context.evaluateScript("a.raw.html").toString(), "<div>new</div>", "for real")
        let made = ask(#"{"op":"write","folder":"f1","writes":[{"html":"<div>fresh</div>"}]}"#)
        check(made.contains("\"n9\"") && made.contains("fresh"), "a new note reports its id and text")
        check(context.exception == nil, "without a script error")

        // The same again through the code that builds the script and reads its
        // answers, up to where osascript would take over.
        context.evaluateScript("var asked; function Application(name) { asked = name; return app; }")
        nonisolated(unsafe) let engine = context
        let library = ScriptedAppleNotes(execute: { source, _ in engine.evaluateScript(source).toString() })
        let text = "\"quoted\" \\ \u{2028} </script> \u{1F600}"
        let html = "<div>\(AppleNotesSync.escape(text))</div>"
        let results = finish { () -> [AppleNoteWriteResult] in
            guard let basis = try? await library.read(["n2"]).first else { return [] }
            return (try? await library.write([.update(basis: basis, html: html), .update(basis: basis, html: "x")], folderID: "f1")) ?? []
        }
        guard results.count == 2, case .written("n2", let now?) = results[0] else { return check(false, "a write is understood") }
        equal(now.body, html, "awkward characters arrive intact")
        equal(results[1], .moved, "and a second write from the same copy is refused")
        equal(finish { try? await library.folders(named: "Jot", knownID: "f3").map(\.id) }, ["f3", "f1"], "the folder used before comes first")
        equal(finish { try? await library.makeFolder(named: "Jot") }, "f9", "a new folder reports its id")
        equal(context.evaluateScript("asked").toString(), "com.apple.Notes", "asking the right app")
    }

    suite("Apple Notes: running a script") {
        // Arithmetic only: this never names an application.
        let output = try? ScriptedAppleNotes.run("JSON.stringify([\(ScriptedAppleNotes.literal("\"\u{2028}é\""))]);", timeout: 20)
        equal(output.flatMap { try? JSONDecoder().decode([String].self, from: Data($0.utf8)) }, ["\u{2028}é"], "answers in JSON")
        let start = Date()
        var stopped = false
        do { _ = try BoundedProcess.run("/bin/sleep", ["20"], timeout: 0.2) } catch { stopped = true }
        check(stopped && Date().timeIntervalSince(start) < 5, "one that hangs is stopped")
        let long = try? BoundedProcess.run("/bin/sh", ["-c", "head -c 300000 /dev/zero | tr '\\0' x"], timeout: 20)
        equal(long?.count, 300_000, "a long answer does not jam")
    }
}

// MARK: - Random edits

/// Every line typed holds a word used nowhere else. Whatever the two sides, the
/// timing and the failures do, each word nobody deleted must still be somewhere.
private func randomChecks() {
    suite("Apple Notes: random edits on both sides lose nothing") {
        var lost: [String] = [], restless: [String] = [], apart: [String] = [], destroyed: [String] = []
        var conflicts = 0, pulls = 0, writes = 0

        for seed in 0..<250 as Range<UInt64> {
            var dice = Dice(state: seed)
            let bench = Bench()
            let notes = bench.notes
            var counter = 0
            /// Words that should still exist, and words somebody removed.
            var alive = Set<String>()

            try? FileManager.default.createDirectory(at: bench.folder.appendingPathComponent("Attachments"), withIntermediateDirectories: true)
            try? Data("ABC".utf8).write(to: bench.folder.appendingPathComponent("Attachments/x.png"))

            func words(in text: String) -> Set<String> {
                Set(text.split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.hasPrefix("w") })
            }
            func everywhere() -> Set<String> {
                var all = Set<String>()
                for note in bench.jot { all.formUnion(words(in: note.text)) }
                for note in notes.notes.values {
                    all.formUnion(words(in: note.text))
                    for object in note.objects { all.formUnion(words(in: object.content)) }
                }
                return all
            }
            func fresh() -> String {
                counter += 1
                let word = "w\(seed)x\(counter)"
                alive.insert(word)
                let shapes = ["\(word)", "- [ ] \(word)", "  - \(word)  ", "\t\(word)", "\u{201C}\(word)\u{201D} -- <b>&amp;", "# \(word)", "\(word) #tag\(word)"]
                return shapes.randomElement(using: &dice)!
            }
            func changed(_ text: String, inJot: Bool) -> String {
                var lines = text.components(separatedBy: "\n")
                switch Int.random(in: 0..<10, using: &dice) {
                case 0..<4: lines.insert(fresh(), at: Int.random(in: 0...lines.count, using: &dice))
                case 4..<6: lines[Int.random(in: 0..<lines.count, using: &dice)] = fresh()
                case 6: lines.remove(at: Int.random(in: 0..<lines.count, using: &dice))
                case 7: lines.insert("", at: Int.random(in: 0...lines.count, using: &dice))
                case 8 where inJot: lines.insert("![320](Attachments/x.png)", at: Int.random(in: 0...lines.count, using: &dice))
                default: lines.shuffle(using: &dice)
                }
                return lines.joined(separator: "\n")
            }
            func side(_ inJot: Bool) -> [String: Set<String>] {
                inJot ? Dictionary(uniqueKeysWithValues: bench.jot.map { ($0.id.uuidString, words(in: $0.text)) })
                    : notes.notes.mapValues { note in
                        note.objects.reduce(into: words(in: note.text)) { $0.formUnion(words(in: $1.content)) }
                    }
            }
            /// Runs an edit by a person. A line taken out of a note may go from
            /// both sides, but a whole note removed must survive on the other.
            func byHand(inJot: Bool, _ edit: () -> Void) {
                let (before, everything) = (side(inJot), everywhere())
                edit()
                let after = side(inJot)
                for (id, had) in before { if let has = after[id] { alive.subtract(had.subtracting(has)) } }
                if after.count < before.count { alive.subtract(everything.subtracting(everywhere())) }
            }
            func editJot() {
                byHand(inJot: true) {
                    let pick = Int.random(in: 0..<10, using: &dice)
                    if bench.jot.isEmpty || pick == 0 {
                        bench.jot.append(Note(text: fresh()))
                    } else {
                        let index = bench.jot.indices.randomElement(using: &dice)!
                        if pick == 1 { bench.jot.remove(at: index) }
                        else if pick == 2, dice.chance(30) { bench.jot[index].text = "" }
                        else { bench.jot[index].text = changed(bench.jot[index].text, inJot: true) }
                    }
                }
            }
            func editNotes() {
                byHand(inJot: false) {
                    let pick = Int.random(in: 0..<12, using: &dice)
                    guard pick != 0, let id = notes.order.randomElement(using: &dice), let note = notes.notes[id] else {
                        notes.add(fresh())
                        return
                    }
                    switch pick {
                    case 1: notes.delete(id)
                    case 2: notes.edit(id) { $0.lines[$0.lines.count - 1].isList = true }
                    case 3:
                        // Typing "#word" in Notes turns the words into a tag.
                        guard note.objects.isEmpty, let line = note.lines.firstIndex(where: { $0.text.contains("#tag") }),
                              let range = note.lines[line].text.range(of: "#tag\\S+", options: .regularExpression) else { return }
                        notes.edit(id) {
                            $0.objects = [.init(id: "t\(counter)", kind: .tag, content: String($0.lines[line].text[range]), fromJot: false)]
                            $0.lines[line].text.replaceSubrange(range, with: "\u{FFFC}")
                        }
                    case 4:
                        notes.edit(id) {
                            $0.lines.append(.init(text: "\u{FFFC}"))
                            $0.objects.append(.init(id: "f\(counter)", kind: .file, content: "", fromJot: false))
                        }
                    case 5: notes.edit(id) { $0.locked.toggle() }
                    default:
                        guard !note.locked, note.objects.isEmpty, !note.lines.contains(where: \.isList) else {
                            notes.edit(id) { $0.lines.append(.init(text: fresh())) }
                            return
                        }
                        notes.setText(id, changed(note.text, inJot: false))
                    }
                }
            }

            for round in 0..<8 {
                for _ in 0..<Int.random(in: 0...3, using: &dice) {
                    if dice.chance(50) { editJot() } else { editNotes() }
                    bench.clock.seconds += [0, 0.3, 5].randomElement(using: &dice)!
                }
                let before = try? Data(contentsOf: bench.stateURL)
                notes.beforeWrite = dice.chance(20) ? { editNotes() } : nil
                notes.afterWrite = dice.chance(10) ? { _ in editNotes() } : nil
                bench.beforeApply = dice.chance(20) ? { editJot() } : nil
                notes.failsAfterWriting = dice.chance(10)
                let result = bench.run(dice.chance(15) ? .pushOnly : .twoWay, wait: [0, 1, 5].randomElement(using: &dice)!)
                conflicts += result.conflicts
                pulls += result.pulled
                if dice.chance(10) {
                    // Quit before the record reached the disk.
                    if let before { try? before.write(to: bench.stateURL) } else { try? FileManager.default.removeItem(at: bench.stateURL) }
                    bench.relaunch()
                } else if dice.chance(5) {
                    try? FileManager.default.removeItem(at: bench.stateURL)
                    bench.relaunch()
                }
                let missing = alive.subtracting(everywhere())
                if !missing.isEmpty { lost.append("seed \(seed) round \(round): \(missing.sorted())") }
                alive.subtract(missing)
            }

            notes.beforeWrite = nil
            notes.afterWrite = nil
            bench.beforeApply = nil
            notes.failsAfterWriting = false
            bench.run()
            let (writesBefore, editsBefore) = (notes.writes, bench.edits)
            for _ in 0..<2 { bench.run() }
            if notes.writes != writesBefore || bench.edits != editsBefore { restless.append("seed \(seed)") }
            let missing = alive.subtracting(everywhere())
            if !missing.isEmpty { lost.append("seed \(seed) at the end: \(missing.sorted())") }

            // Every pair not left alone for a reason must read the same.
            let state = bench.state
            for link in state.links where link.gone == nil && state.reported[link.notes] == nil {
                guard let mine = bench.jot.first(where: { $0.id == link.jot }), let theirs = notes.notes[link.notes],
                      !NotesText.isBlank(mine.text), !NotesText.isBlank(theirs.text),
                      theirs.objects.allSatisfy(\.fromJot) else { continue }
                if !NotesText.same(jot: mine.text, notes: theirs.text) { apart.append("seed \(seed): \(mine.text) | \(theirs.text)") }
            }
            destroyed += notes.destroyed.map { "seed \(seed): \($0)" }
            writes += notes.writes
        }

        equal(Array(lost.prefix(3)), [], "no word is lost")
        equal(Array(restless.prefix(3)), [], "a second sync with no edits does nothing")
        equal(Array(apart.prefix(3)), [], "both sides end up the same")
        equal(Array(destroyed.prefix(3)), [], "nothing made in Notes is destroyed")
        check(conflicts > 100 && pulls > 100 && writes > 500, "and the runs did exercise it (\(conflicts) conflicts, \(pulls) pulls, \(writes) writes)")
    }
}
