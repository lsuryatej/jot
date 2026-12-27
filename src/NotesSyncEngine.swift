import CryptoKit
import Foundation

// The rules of Apple Notes sync, with nothing in them that talks to Notes.
// Everything here is a plain function of text, so it can be tested without
// going near anyone's notes.

/// The text two sides held when they last matched. Both are kept, not one:
/// Notes hands text back slightly altered, and comparing each side with its
/// own past means that alteration is never mistaken for an edit.
struct NotesAgreement: Codable, Equatable {
    var jot: String
    var notes: String
}

enum NotesSyncAction: Equatable {
    case nothing
    /// Both sides already say the same; only the record needs updating.
    case agree
    case push
    case pull
    case conflict
    case createThere
    case createHere
    /// The Jot note is gone. The one in Notes stays, and is not brought back here.
    case unlinkHere
    /// The note in Notes is gone. The Jot note stays, and is not recreated there.
    case unlinkThere
    /// Gone from both, so there is nothing left to remember.
    case forget
    /// Edited in Notes while sync only goes one way: Jot keeps its hands off.
    case leaveEdited
}

enum NotesSyncEngine {
    /// `agreed` nil on a linked note means the link came from 1.7 or a lost
    /// record, and neither side can be presumed right. `held` is what Notes
    /// had straight after a write it did not store as written.
    static func decide(
        linked: Bool,
        agreed: NotesAgreement?,
        held: String? = nil,
        jot: String?,
        notes: String?,
        twoWay: Bool
    ) -> NotesSyncAction {
        func blank(_ text: String) -> Bool { NotesText.isBlank(text) }

        guard linked else {
            if let jot, notes == nil { return blank(jot) ? .nothing : .createThere }
            if let notes, jot == nil { return twoWay && !blank(notes) ? .createHere : .nothing }
            return .nothing
        }
        guard let jot else { return notes == nil ? .forget : .unlinkHere }
        guard let notes else { return .unlinkThere }

        if let held {
            if NotesText.same(jot: jot, notes: notes) { return .agree }
            // Nothing moved over there since: writing again would only be
            // mangled again, and reading it would bring the mangling here.
            if NotesText.notesKey(notes) == NotesText.notesKey(held) { return .nothing }
            guard twoWay else { return .leaveEdited }
            if blank(notes) { return .nothing }
            return blank(jot) ? .pull : .conflict
        }

        guard let agreed else {
            if NotesText.same(jot: jot, notes: notes) { return .agree }
            if blank(jot) { return twoWay && !blank(notes) ? .pull : .nothing }
            // 1.7 lost indentation on the way over. That is not an edit.
            if blank(notes) || NotesText.sameAsOldPush(jot: jot, notes: notes) { return .push }
            return twoWay ? .conflict : .leaveEdited
        }

        let jotChanged = NotesText.jotKey(jot) != NotesText.jotKey(agreed.jot)
        let notesChanged = NotesText.notesKey(notes) != NotesText.notesKey(agreed.notes)

        // An emptied note counts as deleted, and deleting never crosses over.
        guard notesChanged else { return jotChanged && !blank(jot) ? .push : .nothing }
        if NotesText.same(jot: jot, notes: notes) { return .agree }
        if blank(notes) { return jotChanged && !blank(jot) ? .push : .nothing }
        guard twoWay else { return jotChanged ? .leaveEdited : .nothing }
        return jotChanged && !blank(jot) ? .conflict : .pull
    }

    /// Jot's version of a note both sides changed. The marker goes on its own
    /// line above so the text underneath is exactly what was typed.
    static func conflictCopy(of note: Note, at date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HHmm"
        let words = NotesText.lines(note.text).map(\.raw).filter { NotesText.imagePath($0) == nil }
        let title = Note(text: words.joined(separator: "\n")).menuTitle
        return "Conflict: \(title), \(formatter.string(from: date))\n\n\(note.text)"
    }
}

// MARK: - Text

/// Comparing and merging text that has been through Notes and back.
enum NotesText {
    /// Stands in for something in the middle of a line that scripting cannot
    /// read, such as a tag.
    static let placeholder = "[in Apple Notes]"
    /// What `plaintext` holds where an attachment, image or tag sits.
    static let object: Unicode.Scalar = "\u{FFFC}"

    struct Line: Equatable {
        var raw: String
        /// Whatever ended the line, so an untouched line is put back exactly.
        var ending: String
    }

    static func lines(_ text: String) -> [Line] {
        var result: [Line] = []
        var current = String.UnicodeScalarView()
        let scalars = Array(text.unicodeScalars)
        var i = 0
        while i < scalars.count {
            switch scalars[i] {
            case "\r" where i + 1 < scalars.count && scalars[i + 1] == "\n":
                result.append(Line(raw: String(current), ending: "\r\n"))
                current = .init()
                i += 1
            case "\n", "\r", "\u{2028}", "\u{2029}":
                result.append(Line(raw: String(current), ending: String(scalars[i])))
                current = .init()
            default:
                current.append(scalars[i])
            }
            i += 1
        }
        result.append(Line(raw: String(current), ending: ""))
        return result
    }

    static func joined(_ lines: [Line]) -> String {
        var text = ""
        for (index, line) in lines.enumerated() {
            text += line.raw
            if index < lines.count - 1 { text += line.ending.isEmpty ? "\n" : line.ending }
        }
        return text
    }

    /// Everything Notes, HTML or a phone keyboard may do to a line without
    /// anyone having edited it.
    private static func fold(_ line: String) -> String {
        var out = String.UnicodeScalarView()
        for scalar in line.precomposedStringWithCanonicalMapping.unicodeScalars {
            switch scalar {
            case "\t": out.append(contentsOf: "    ".unicodeScalars)
            case "\u{00A0}", "\u{2007}", "\u{202F}": out.append(" ")
            case "\u{201C}", "\u{201D}": out.append("\"")
            case "\u{2018}", "\u{2019}": out.append("'")
            case "\u{2026}": out.append(contentsOf: "...".unicodeScalars)
            case "\u{2014}": out.append(contentsOf: "--".unicodeScalars)
            case "\u{FEFF}", "\u{200B}": break
            case object: out.append(contentsOf: placeholder.unicodeScalars)
            case let s where s.value < 0x20 || s.value == 0x7F: break
            default: out.append(scalar)
            }
        }
        return String(out)
    }

    static func key(_ line: String) -> String {
        var folded = Substring(fold(line))
        while folded.last == " " { folded.removeLast() }
        return String(folded)
    }

    static func isBlank(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy {
            $0 == object || $0 == "\u{FEFF}" || $0 == "\u{200B}" || CharacterSet.whitespacesAndNewlines.contains($0)
        }
    }

    /// The path when a line is an image reference and nothing else, which is
    /// the shape that is sent over as a real picture.
    static func imagePath(_ line: String) -> String? {
        guard line.contains("![") else { return nil }
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        let found = Attachments.references(in: trimmed)
        guard found.count == 1, found[0].range.length == (trimmed as NSString).length else { return nil }
        return found[0].path
    }

    /// A line in Notes holding only attachments.
    private static func isObjectLine(_ line: String) -> Bool {
        line.unicodeScalars.contains(object) && isBlank(line)
    }

    private static func trimmingBlanks(_ keys: [String]) -> [String] {
        guard let first = keys.firstIndex(where: { !$0.isEmpty }),
              let last = keys.lastIndex(where: { !$0.isEmpty }) else { return [] }
        return Array(keys[first...last])
    }

    /// For comparing a Jot note with its own past. Pictures count; the width
    /// one is shown at does not, since Notes never sees it.
    static func jotKey(_ text: String) -> [String] {
        trimmingBlanks(lines(text).map { line in imagePath(line.raw).map { "![](\($0))" } ?? key(line.raw) })
    }

    /// For comparing a note in Notes with its own past.
    static func notesKey(_ text: String) -> [String] {
        trimmingBlanks(lines(text).filter { !isObjectLine($0.raw) }.map { key($0.raw) })
    }

    /// The words on each side, pictures left out: Notes shows a picture where
    /// Jot has a reference line.
    private static func words(jot: String, notes: String) -> (jot: [String], notes: [String], hasImages: Bool) {
        let jotLines = lines(jot)
        let paths = Set(jotLines.compactMap { imagePath($0.raw) })
        let left = jotLines.filter { imagePath($0.raw) == nil }.map { key($0.raw) }
        let right = lines(notes)
            .filter { !isObjectLine($0.raw) && !(imagePath($0.raw).map(paths.contains) ?? false) }
            .map { key($0.raw) }
        return (trimmingBlanks(left), trimmingBlanks(right), !paths.isEmpty)
    }

    static func same(jot: String, notes: String) -> Bool {
        let (left, right, hasImages) = words(jot: jot, notes: notes)
        if left == right { return true }
        // A picture may read back as an empty line rather than a marker.
        return hasImages && left.filter { !$0.isEmpty } == right.filter { !$0.isEmpty }
    }

    /// Whether Notes holds what 1.7 would have made of this text: runs of
    /// spaces collapsed, and the title repeated on a note only pushed once.
    static func sameAsOldPush(jot: String, notes: String) -> Bool {
        func loose(_ keys: [String]) -> [String] {
            keys.map { $0.split(separator: " ").joined(separator: " ") }.filter { !$0.isEmpty }
        }
        let (left, right, _) = words(jot: jot, notes: notes)
        let mine = loose(left), theirs = loose(right)
        return mine == theirs || loose([key(Note(text: jot).title)]) + mine == theirs
    }

    /// A quick lookup key: texts that are `same` always share it.
    static func matchKey(jot: String) -> String {
        words(jot: jot, notes: "").jot.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    static func matchKey(notes: String) -> String {
        notesKey(notes).filter { !$0.isEmpty && imagePath($0) == nil }.joined(separator: "\n")
    }

    // MARK: Pulling

    struct Merge: Equatable {
        var text: String
        /// Words in Jot would go, next to something in Notes that could not be
        /// read and may be those same words. The caller keeps a copy.
        var losesText = false
    }

    /// Brings the text over from Notes, line by line: a line that differs only
    /// by noise keeps Jot's own characters, and Jot's pictures always stay.
    ///
    /// `foreignObjects` says Notes holds attachments that are not Jot's
    /// pictures. Notes turns a typed `#tag` into one, so a Jot line that would
    /// vanish beside one is kept instead.
    static func merge(jot: String, notes: String, foreignObjects: Bool) -> Merge {
        let mine = lines(jot)
        let paths = Set(mine.compactMap { imagePath($0.raw) })
        func isWord(_ line: Line) -> Bool { imagePath(line.raw) == nil && !key(line.raw).isEmpty }

        // Blank lines at either end are Jot's own business; Notes drops them.
        var before: [Line] = [], core: [Line] = [], after: [Line] = []
        if let first = mine.firstIndex(where: isWord), let last = mine.lastIndex(where: isWord) {
            before = Array(mine[..<first])
            core = Array(mine[first...last])
            after = Array(mine[(last + 1)...])
        } else if let last = mine.lastIndex(where: { imagePath($0.raw) != nil }) {
            before = Array(mine[...last])
            after = Array(mine[(last + 1)...])
        }

        var theirs = lines(notes).map(\.raw).filter { line in
            if isObjectLine(line) { return foreignObjects }
            return !(imagePath(line).map(paths.contains) ?? false)
        }
        while let line = theirs.first, key(line).isEmpty { theirs.removeFirst() }
        while let line = theirs.last, key(line).isEmpty { theirs.removeLast() }

        let myKeys = core.filter { imagePath($0.raw) == nil }.map { key($0.raw) }
        let theirKeys = theirs.map { isObjectLine($0) ? String(object) : key($0) }
        let (removed, inserted) = differences(from: myKeys, to: theirKeys)

        var out = before
        var losesText = false
        var i = 0, word = 0, j = 0
        while i < core.count || j < theirs.count {
            var gone: [Line] = []
            var pictures: [(line: Line, after: Int)] = []
            while i < core.count {
                if imagePath(core[i].raw) != nil {
                    pictures.append((core[i], gone.count))
                } else if removed.contains(word) {
                    gone.append(core[i])
                    word += 1
                } else {
                    break
                }
                i += 1
            }
            var arrived: [String] = []
            while j < theirs.count, inserted.contains(j) {
                arrived.append(theirs[j])
                j += 1
            }
            // The empty line a picture can read back as is not a new line.
            for _ in pictures {
                if let index = arrived.firstIndex(where: { key($0).isEmpty }) { arrived.remove(at: index) }
            }

            var unread = false
            var settled: [Line] = []
            for line in arrived {
                guard line.unicodeScalars.contains(object) else {
                    settled.append(Line(raw: plainSpaces(line), ending: ""))
                    continue
                }
                if let match = gone.firstIndex(where: { fits($0.raw, around: line) }) {
                    settled.append(gone.remove(at: match))
                } else {
                    unread = true
                    if !isObjectLine(line) {
                        settled.append(Line(
                            raw: plainSpaces(line).replacingOccurrences(of: String(object), with: placeholder),
                            ending: ""
                        ))
                    }
                }
            }
            if unread, gone.contains(where: { !key($0.raw).isEmpty }) { losesText = true }

            var next = 0
            for (count, line) in settled.enumerated() {
                while next < pictures.count, pictures[next].after <= count {
                    out.append(pictures[next].line)
                    next += 1
                }
                out.append(line)
            }
            out += pictures[next...].map(\.line)

            if i < core.count {
                out.append(core[i])
                i += 1
                word += 1
                j += 1
            }
        }
        return Merge(text: joined(out + after), losesText: losesText)
    }

    /// HTML needs non-breaking spaces to hold indentation. They are not
    /// something anyone typed.
    private static func plainSpaces(_ line: String) -> String {
        line.replacingOccurrences(of: "\u{00A0}", with: " ")
    }

    /// Whether `line` is what `notesLine` would read as with its unreadable
    /// parts filled in.
    private static func fits(_ line: String, around notesLine: String) -> Bool {
        let filler = isObjectLine(notesLine) ? "#\\S+" : "\\S.*?"
        let pattern = notesLine.trimmingCharacters(in: .whitespaces).components(separatedBy: String(object))
            .map { NSRegularExpression.escapedPattern(for: fold($0)) }
            .joined(separator: filler)
        return key(line).range(of: "^\\s*\(pattern)\\s*$", options: .regularExpression) != nil
    }

    /// Positions dropped from `old` and added in `new`.
    private static func differences(from old: [String], to new: [String]) -> (Set<Int>, Set<Int>) {
        var start = 0
        while start < min(old.count, new.count), old[start] == new[start] { start += 1 }
        var end = 0
        while end < min(old.count, new.count) - start,
              old[old.count - 1 - end] == new[new.count - 1 - end] { end += 1 }
        let a = old[start..<(old.count - end)], b = new[start..<(new.count - end)]
        // The diff is quadratic at worst. Past this size a rewritten middle is
        // simply replaced; that costs a line's exact spacing, never its words.
        guard a.count < 3000, b.count < 3000 else { return (Set(a.indices), Set(b.indices)) }
        var removed = Set<Int>(), inserted = Set<Int>()
        for change in Array(b).difference(from: Array(a)) {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset + start)
            case .insert(let offset, _, _): inserted.insert(offset + start)
            }
        }
        return (removed, inserted)
    }
}

// MARK: - Guard

/// Why a note in Notes was left alone.
enum NotesRefusal: String, Codable, Equatable {
    case locked, shared, list, link, table, attachment, tag, formatting, unreadable
    /// Notes changed the text while saving it, so neither copy is trusted over the other.
    case notStored
    /// Edited in Notes while sync only goes one way.
    case edited
    /// Not in Apple Notes any more, and edited in Jot since.
    case deleted

    var explanation: String {
        switch self {
        case .locked: return "It is locked in Apple Notes."
        case .shared: return "It is shared with other people."
        case .list: return "It has a list or checklist made in Apple Notes, which Jot would flatten."
        case .link: return "It has a link Jot would remove."
        case .table: return "It has a table Jot would remove."
        case .attachment: return "It has an attachment or picture that Jot did not put there."
        case .tag: return "It has a tag, mention, file or drawing Jot would remove."
        case .formatting: return "It has formatting made in Apple Notes, which Jot would remove."
        case .unreadable: return "Jot could not check what is in it."
        case .notStored: return "Apple Notes did not keep the text as Jot wrote it."
        case .edited: return "It was edited in Apple Notes, and sync only goes one way."
        case .deleted: return "It is no longer in the Jot folder in Apple Notes."
        }
    }
}

/// What a note held straight after Jot wrote it. Anything beyond this was
/// added over there.
struct NotesShape: Codable, Equatable {
    var attachments: [String] = []
    /// Attachment markers in the plain text.
    var objects = 0
    /// Digest of each picture in the body.
    var images: [String] = []
    /// Tags below the title that Notes added by itself, and how many.
    var markup: [String: Int] = [:]
}

enum NotesGuard {
    private struct Body {
        var images: [String] = []
        var names = Set<String>()
        var titleTags = Set<String>()
        var markup: [String: Int] = [:]
    }

    /// Nil when writing would lose nothing Jot can detect. Works from what is
    /// allowed, not from what is known to be bad, so markup nobody thought of
    /// is refused too.
    ///
    /// Not everything shows through scripting: a link given its own words in
    /// Notes reads back as those words alone, and a drawing made on top of one
    /// of Jot's pictures looks like the picture.
    ///
    /// `ownImages` is base64 of the pictures this Jot note refers to, asked
    /// for only when the attachment ids are not ones Jot recorded.
    static func refusal(for note: AppleNote, written: NotesShape?, ownImages: () -> Set<String>) -> NotesRefusal? {
        if note.locked { return .locked }
        if note.shared { return .shared }
        guard let attachments = note.attachments, let body = parse(note.body) else { return .unreadable }

        if !body.names.isDisjoint(with: ["ul", "ol", "li", "dl"]) { return .list }
        if body.names.contains("a") { return .link }
        if !body.names.isDisjoint(with: ["table", "tr", "td", "th"]) { return .table }

        let known = written ?? NotesShape()
        let objects = objectCount(note.text)
        if Set(attachments).isSubset(of: known.attachments) {
            // A picture deleted over there frees no room for a tag.
            let missing = known.attachments.count - attachments.count
            if body.images.count > max(0, known.images.count - missing) { return .attachment }
            // Attachment ids vouch for the pictures only if there is one each.
            if body.images.count > attachments.count,
               !count(body.images.map(digest)).allSatisfy({ $0.value <= count(known.images)[$0.key, default: 0] }) {
                return .attachment
            }
            if objects > max(0, known.objects - missing) { return .tag }
        } else {
            guard !body.images.isEmpty, body.images.count == attachments.count,
                  Set(body.images).isSubset(of: ownImages()) else { return .attachment }
            if objects > attachments.count { return .tag }
        }

        if !body.titleTags.isSubset(of: ["div", "br", "img", "h1", "b", "span", "font"]) { return .formatting }
        if !body.markup.allSatisfy({ $0.value <= known.markup[$0.key, default: 0] }) { return .formatting }
        return nil
    }

    /// Whether Notes holds attachments beyond the pictures Jot put there.
    static func hasForeignObjects(_ note: AppleNote, written: NotesShape?, ownImages: () -> Set<String>) -> Bool {
        switch refusal(for: note, written: written, ownImages: ownImages) {
        case nil: return false
        case .locked, .shared, .list, .link, .table, .formatting:
            // Those stopped the check early, so look at the markers directly.
            return objectCount(note.text) > (written?.objects ?? 0)
                || !Set(note.attachments ?? []).isSubset(of: written?.attachments ?? [])
        default: return true
        }
    }

    static func shape(of note: AppleNote) -> NotesShape? {
        guard let attachments = note.attachments, let body = parse(note.body) else { return nil }
        return NotesShape(
            attachments: attachments, objects: objectCount(note.text),
            images: body.images.map(digest), markup: body.markup
        )
    }

    private static func objectCount(_ text: String) -> Int {
        text.unicodeScalars.reduce(0) { $0 + ($1 == NotesText.object ? 1 : 0) }
    }

    private static func count(_ items: [String]) -> [String: Int] {
        items.reduce(into: [:]) { $0[$1, default: 0] += 1 }
    }

    private static func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static let tag = try? NSRegularExpression(pattern: "<\\s*(/?)\\s*([a-zA-Z][a-zA-Z0-9-]*)([^<>]*)>")

    /// Nil when the HTML is not the simple thing Notes is known to give.
    private static func parse(_ html: String) -> Body? {
        guard let tag else { return nil }
        let ns = html as NSString
        let matches = tag.matches(in: html, range: NSRange(location: 0, length: ns.length))
        // Text has its angle brackets escaped, so a stray one is something
        // this does not understand.
        guard matches.count == html.utf8.reduce(0, { $0 + ($1 == UInt8(ascii: "<") ? 1 : 0) }) else { return nil }

        var body = Body()
        // Notes styles the first line as the title by itself.
        var inTitle = true
        for match in matches {
            let closing = match.range(at: 1).length > 0
            let name = ns.substring(with: match.range(at: 2)).lowercased()
            if closing {
                if inTitle, name == "div" || name == "h1" { inTitle = false }
                continue
            }
            let attributes = ns.substring(with: match.range(at: 3))
                .trimmingCharacters(in: CharacterSet(charactersIn: "/").union(.whitespacesAndNewlines))
            body.names.insert(name)
            if name == "img" {
                body.images.append(payload(of: attributes))
            } else if inTitle {
                body.titleTags.insert(name)
            } else if !((name == "div" || name == "br") && attributes.isEmpty) {
                body.markup[attributes.isEmpty ? name : "\(name) \(attributes)", default: 0] += 1
            }
        }
        return body
    }

    /// The base64 of an embedded picture, or the whole tag when there is none.
    private static func payload(of attributes: String) -> String {
        guard let start = attributes.range(of: ";base64,") else { return attributes }
        let rest = attributes[start.upperBound...]
        return rest.prefix { $0 != "\"" && $0 != "'" }.filter { !$0.isWhitespace }
    }
}
