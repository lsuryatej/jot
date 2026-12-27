import Foundation

// Everything runs in throwaway temp directories: an export test must never be
// able to write into, or read from, the user's real Jot folder.

private func makeTempDirectory(_ label: String) -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("jot-export-\(label)-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func readText(_ url: URL) -> String? {
    (try? Data(contentsOf: url)).flatMap { String(data: $0, encoding: .utf8) }
}

private func listing(_ url: URL) -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).sorted()
}

func runNoteExporterTests() {
    let fm = FileManager.default

    suite("NoteExporter: file names") {
        let none = Set<String>()
        equal(NoteExporter.fileName(for: Note(text: "Groceries\nmilk"), taken: none),
              "Groceries.md", "first line becomes the file name")
        equal(NoteExporter.fileName(for: Note(text: "# Plan for Q3\nbody"), taken: none),
              "Plan for Q3.md", "heading hashes are stripped via Note.title")
        equal(NoteExporter.fileName(for: Note(text: "a/b\\c:d*e?f\"g<h>i|j"), taken: none),
              "a-b-c-d-e-f-g-h-i-j.md", "illegal characters become dashes")
        equal(NoteExporter.fileName(for: Note(text: "  spaced \t\u{7}  out  "), taken: none),
              "spaced out.md", "whitespace and control characters collapse")
        for (title, name) in [
            ("Call about **the card**, ref ==4471==", "Call about the card, ref 4471.md"),
            ("***both*** and *one* and `ls -l`", "both and one and ls -l.md"),
            ("==**nested**== words", "nested words.md"),
            ("2*3*4 budget", "2-3-4 budget.md"), ("a == b == c", "a == b == c.md"), ("**", "--.md"),
        ] {
            equal(NoteExporter.fileName(for: Note(text: title), taken: none), name, "markers stay out of the name: \(title)")
        }
        equal(NoteExporter.fileName(for: Note(text: "..hidden"), taken: none),
              "hidden.md", "leading dots are trimmed so the file is not hidden")
        equal(NoteExporter.fileName(for: Note(text: "..."), taken: none),
              "Untitled note.md", "a title that sanitizes to nothing falls back")

        let long = String(repeating: "x", count: 120)
        equal(NoteExporter.fileName(for: Note(text: long), taken: none),
              String(repeating: "x", count: 80) + ".md", "names are capped at 80 characters")
        let flags = String(repeating: "\u{1F1EF}\u{1F1F5}", count: 90)
        let flagName = NoteExporter.fileName(for: Note(text: flags), taken: none)
        // 8 bytes a flag. 80 of them would be a name no Mac can create.
        equal(flagName, String(repeating: "\u{1F1EF}\u{1F1F5}", count: 25) + ".md",
              "the cap counts bytes too and never splits a character")

        equal(NoteExporter.fileName(for: Note(text: "Todo"), taken: ["todo.md"]),
              "Todo 2.md", "taken names compare case-insensitively")
        equal(NoteExporter.fileName(for: Note(text: "Todo"), taken: ["Todo.md", "TODO 2.md"]),
              "Todo 3.md", "suffix keeps counting past taken suffixes")
    }

    suite("NoteExporter: referenced attachments") {
        let text = """
        ![320](Attachments/A.png) and ![](Attachments/B.png)
        again ![100](Attachments/A.png)
        ![](https://example.com/x.png) ![](Attachments/../secret.png) ![](Other/C.png)
        """
        equal(NoteExporter.referencedAttachments(in: text),
              ["Attachments/A.png", "Attachments/B.png"],
              "in order, unique, only flat paths inside Attachments/")
        equal(NoteExporter.referencedAttachments(in: "no images here"), [], "plain text has none")
    }

    suite("NoteExporter: export") {
        let source = makeTempDirectory("src")
        let dest = makeTempDirectory("dest")
        defer {
            try? fm.removeItem(at: source)
            try? fm.removeItem(at: dest)
        }
        let imageA = Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3])
        let imageUnused = Data([9, 9, 9])
        try? imageA.write(to: source.appendingPathComponent("A.png"))
        try? imageUnused.write(to: source.appendingPathComponent("Unused.png"))

        let original = Data("original bytes".utf8)
        try? original.write(to: dest.appendingPathComponent("Existing.md"))

        let notes = [
            Note(text: "Shopping\n- [ ] eggs\n![320](Attachments/A.png)\n"),
            Note(text: "   \n\n"),
            Note(text: "Shopping\nsecond list ![](Attachments/A.png)"),
            Note(text: "# Existing\nnew content"),
            Note(text: "Broken\n![](Attachments/Gone.png)"),
        ]
        var summary: NoteExporter.ExportSummary?
        do {
            summary = try NoteExporter.export(notes: notes, attachmentsDirectory: source, to: dest)
        } catch {
            check(false, "export threw \(error)")
        }

        equal(summary?.filesWritten ?? [],
              ["Shopping.md", "Shopping 2.md", "Existing 2.md", "Broken.md"],
              "non-blank notes each get a unique file; blank skipped")
        equal(readText(dest.appendingPathComponent("Shopping.md")), notes[0].text, "text written verbatim")
        equal(readText(dest.appendingPathComponent("Shopping 2.md")), notes[2].text, "duplicate title text intact")
        equal(readText(dest.appendingPathComponent("Existing 2.md")), notes[3].text, "collision uses a new name")
        equal(try? Data(contentsOf: dest.appendingPathComponent("Existing.md")), original,
              "existing file in destination is untouched")
        equal(listing(dest), ["Attachments", "Broken.md", "Existing 2.md", "Existing.md", "Shopping 2.md", "Shopping.md"],
              "no extra files written")

        let attachments = dest.appendingPathComponent("Attachments")
        equal(listing(attachments), ["A.png"], "shared image copied once, unreferenced one not copied")
        equal(try? Data(contentsOf: attachments.appendingPathComponent("A.png")), imageA, "image bytes copied")
        equal(summary?.attachmentsCopied, 1, "one attachment counted")
        equal(summary?.missingAttachments ?? [], ["Attachments/Gone.png"], "missing attachment reported, not thrown")

        // A second export into the same folder: nothing overwritten, and the
        // image already there counts as present without being recopied.
        let again = try? NoteExporter.export(notes: [notes[0]], attachmentsDirectory: source, to: dest)
        equal(again?.filesWritten ?? [], ["Shopping 3.md"], "re-export picks the next free name")
        equal(again?.attachmentsCopied, 1, "already-present attachment counts as present")
        equal(readText(dest.appendingPathComponent("Shopping.md")), notes[0].text, "first export left intact")
    }

    suite("NoteExporter: no images, no Attachments folder") {
        let source = makeTempDirectory("src2")
        let dest = makeTempDirectory("dest2")
        defer {
            try? fm.removeItem(at: source)
            try? fm.removeItem(at: dest)
        }
        let summary = try? NoteExporter.export(
            notes: [Note(text: "Just words"), Note(text: "")],
            attachmentsDirectory: source,
            to: dest
        )
        equal(summary, NoteExporter.ExportSummary(filesWritten: ["Just words.md"], attachmentsCopied: 0, missingAttachments: []),
              "summary for a text-only export")
        equal(listing(dest), ["Just words.md"], "no Attachments directory created")
    }

    suite("file names read past inline images") {
        let screenshotFirst = Note(text: "![320](Attachments/1F2E.png)\nMeeting notes\nmore")
        equal(NoteExporter.fileName(for: screenshotFirst, taken: []), "Meeting notes.md", "the first line of words names the file")
        let inline = Note(text: "Plan ![200](Attachments/A.png) for Q3")
        equal(NoteExporter.fileName(for: inline, taken: []), "Plan for Q3.md", "image markup inside a line is dropped, spacing collapsed")
        let onlyImage = Note(text: "![320](Attachments/1F2E.png)")
        equal(NoteExporter.fileName(for: onlyImage, taken: []), "Image.md", "a note that is only an image is named Image")
        equal(NoteExporter.fileName(for: Note(text: "# Heading\nbody"), taken: []), "Heading.md", "headings still strip their hashes")
    }
}
