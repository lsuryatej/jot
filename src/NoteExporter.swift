import Foundation

/// Writes notes out as a folder of Markdown files.
///
/// `Note.text` is already Markdown (headings, checklists and images all stay
/// in the file; only the display folds the markers away), so export is a file
/// write rather than a conversion. Image links are left exactly as they are and
/// the referenced files are copied into `<dest>/Attachments/`, which makes the
/// folder open as an Obsidian vault with every image resolving.
///
/// Free of AppKit on purpose: everything here is file-system logic, testable
/// with a temp directory. The menu and the folder picker live elsewhere.
enum NoteExporter {
    struct ExportSummary: Equatable {
        /// File names (not paths) of the notes written, in note order.
        var filesWritten: [String]
        /// Attachments present in the destination afterwards: copied now, or
        /// already there under the same content-addressed name.
        var attachmentsCopied: Int
        /// Referenced paths (`Attachments/<file>`) whose source file was gone.
        /// Reported rather than thrown: one deleted screenshot should not cost
        /// the user the export of every other note.
        var missingAttachments: [String]
    }

    static let fileExtension = "md"
    static let maximumNameLength = 80
    static let maximumNameBytes = 200
    static let fallbackName = "Untitled note"
    /// Device names Windows refuses whatever the extension, which would stop
    /// a synced or shared folder at that file.
    private static let reservedNames: Set<String> = Set(
        ["con", "prn", "aux", "nul"] + (1...9).flatMap { ["com\($0)", "lpt\($0)"] }
    )

    // MARK: - File names

    /// A file name for `note` that collides with nothing in `taken`.
    ///
    /// `taken` is compared case-insensitively because APFS is usually
    /// case-insensitive: "Todo.md" and "todo.md" are the same file there, and
    /// treating them as different would overwrite one with the other.
    static func fileName(for note: Note, taken: Set<String>) -> String {
        numbered(sanitizedBaseName(exportTitle(for: note)), takenLowercased: Set(taken.map { $0.lowercased() }))
    }

    /// `base.md`, or `base 2.md` and up while the name is taken. The names in
    /// `lowered` must already be lowercased.
    static func numbered(_ base: String, takenLowercased lowered: Set<String>) -> String {
        var candidate = "\(base).\(fileExtension)"
        var counter = 2
        while lowered.contains(candidate.lowercased()) {
            candidate = "\(base) \(counter).\(fileExtension)"
            counter += 1
        }
        return candidate
    }

    /// Bold, italic, code and highlight markers are for reading inside a note;
    /// in a file name `**the card**` would come out as `--the card--`. Only
    /// where they wrap whole words, so `2*3*4` is left as it is.
    private static func withoutMarkers(_ title: String) -> String {
        // A name is far shorter than this, and a title can be a pasted page.
        var title = String(title.prefix(400))
        for (marker, own) in [(#"\*{1,3}"#, "*"), ("==", "="), ("`", "`")] {
            title = title.replacingOccurrences(
                of: #"(?<![\w\#(own)])(\#(marker))(?=\S)(.+?)(?<=\S)\1(?![\w\#(own)])"#, with: "$2",
                options: .regularExpression
            )
        }
        return title
    }

    /// `Note.title`, but read past inline images: a note that starts with a
    /// pasted screenshot used to export as `![320](Attachments-<uuid>.png).md`.
    /// Image markdown is removed line by line before the title is taken, so
    /// the first line of actual words names the file. A note that is only
    /// images is named "Image".
    ///
    /// Stops at the first line with words in it: while a new note is being
    /// written its file name follows the title, so this runs on every save.
    static func exportTitle(for note: Note) -> String {
        var hasImage = false
        for line in note.text.lazy.split(omittingEmptySubsequences: true, whereSeparator: { $0 == "\n" || $0 == "\r\n" }) {
            var words = String(line)
            if words.contains("![") {
                for reference in Attachments.references(in: words).reversed() {
                    hasImage = true
                    words = (words as NSString).replacingCharacters(in: reference.range, with: "")
                }
            }
            let title = Note(text: words)
            if !title.isBlank { return withoutMarkers(title.title) }
        }
        return hasImage ? "Image" : fallbackName
    }

    /// The title, made safe to use as a file name on macOS and on the places
    /// an exported vault tends to travel (Windows shares, Dropbox, Git).
    static func sanitizedBaseName(_ title: String) -> String {
        // `/` and `:` are the only characters HFS+/APFS actually reject (Finder
        // shows `:` as `/`), but the rest break on other file systems or need
        // quoting in a shell, and nobody loses meaning when they become `-`.
        let illegal: Set<Character> = ["/", "\\", ":", "*", "?", "\"", "<", ">", "|"]
        var cleaned = ""
        var lastWasSpace = false
        for character in title {
            if character.isWhitespace || character.unicodeScalars.contains(where: isControl) {
                // Control characters count as whitespace here so a stray tab or
                // escape collapses into the surrounding gap instead of a `-`.
                if !lastWasSpace { cleaned.append(" ") }
                lastWasSpace = true
            } else if illegal.contains(character) {
                cleaned.append("-")
                lastWasSpace = false
            } else {
                cleaned.append(character)
                lastWasSpace = false
            }
        }
        // A leading dot makes the file hidden in Finder, which would look like
        // the export silently dropped the note.
        var trimmed = Substring(cleaned).drop { $0 == "." || $0 == " " }
        // Character-based prefix, so a flag or a family emoji is never split
        // into half a grapheme.
        if trimmed.count > maximumNameLength {
            trimmed = trimmed.prefix(maximumNameLength)
        }
        // 80 characters can still be far more than the 255 bytes a name may
        // have: a family emoji alone is 25. Some are left over for a number,
        // the conflict stamp and the extension.
        while trimmed.utf8.count > maximumNameBytes { trimmed.removeLast() }
        let result = trimmed.trimmingCharacters(in: .whitespaces)
        if result.isEmpty { return fallbackName }
        return reservedNames.contains(result.lowercased()) ? result + " note" : result
    }

    private static func isControl(_ scalar: Unicode.Scalar) -> Bool {
        CharacterSet.controlCharacters.contains(scalar)
    }

    // MARK: - Attachments

    /// Relative paths (`Attachments/<file>`) of the images `text` references,
    /// in first-appearance order, without duplicates.
    ///
    /// Uses the same pattern the editor renders with, so anything that shows
    /// as an image in Jot gets exported. Only flat paths inside the attachments
    /// directory qualify: a remote URL needs no copying, and a `..` path must
    /// never let an export read files outside it.
    static func referencedAttachments(in text: String) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for reference in Attachments.references(in: text) {
            let path = reference.path
            guard attachmentFileName(from: path) != nil, seen.insert(path).inserted else { continue }
            result.append(path)
        }
        return result
    }

    /// The bare file name inside the attachments directory, or nil when the
    /// path points anywhere else.
    private static func attachmentFileName(from path: String) -> String? {
        let prefix = Attachments.directoryName + "/"
        guard path.hasPrefix(prefix) else { return nil }
        let file = String(path.dropFirst(prefix.count))
        guard !file.isEmpty, !file.contains("/"), file != ".", file != ".." else { return nil }
        return file
    }

    // MARK: - Export

    /// Writes one `.md` per non-blank note into `destination` and copies the
    /// images they reference into `destination/Attachments/`.
    ///
    /// Never overwrites: names already in the folder count as taken, and the
    /// write itself refuses to replace a file, so a race with something else
    /// writing there fails loudly instead of destroying data.
    static func export(
        notes: [Note],
        attachmentsDirectory: URL,
        to destination: URL,
        fileManager: FileManager = .default
    ) throws -> ExportSummary {
        var summary = ExportSummary(filesWritten: [], attachmentsCopied: 0, missingAttachments: [])
        var taken = Set(try fileManager.contentsOfDirectory(atPath: destination.path))
        var attachmentPaths: [String] = []
        var seenAttachments = Set<String>()

        for note in notes where !note.isBlank {
            let name = fileName(for: note, taken: taken)
            taken.insert(name)
            try Data(note.text.utf8).write(
                to: destination.appendingPathComponent(name, isDirectory: false),
                options: .withoutOverwriting
            )
            summary.filesWritten.append(name)
            // Collected across notes so an image two notes share is copied once.
            for path in referencedAttachments(in: note.text) where seenAttachments.insert(path).inserted {
                attachmentPaths.append(path)
            }
        }

        let targetDirectory = destination.appendingPathComponent(Attachments.directoryName, isDirectory: true)
        for path in attachmentPaths {
            guard let file = attachmentFileName(from: path) else { continue }
            let target = targetDirectory.appendingPathComponent(file, isDirectory: false)
            // Attachment names are UUIDs minted on paste, so a same-named file
            // already in the destination is this image from an earlier export.
            if fileManager.fileExists(atPath: target.path) {
                summary.attachmentsCopied += 1
                continue
            }
            let source = attachmentsDirectory.appendingPathComponent(file, isDirectory: false)
            guard fileManager.fileExists(atPath: source.path) else {
                summary.missingAttachments.append(path)
                continue
            }
            // Created lazily so an export with no images leaves no empty folder.
            try fileManager.createDirectory(at: targetDirectory, withIntermediateDirectories: true)
            try fileManager.copyItem(at: source, to: target)
            summary.attachmentsCopied += 1
        }
        return summary
    }
}
