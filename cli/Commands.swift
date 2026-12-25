import Foundation

/// The `jot` command: arguments and input in, text and an exit code out. The
/// process itself (standard input, the terminal, exiting) is in `main.swift`,
/// so that the tests can call this.
struct JotCommand {
    enum Input {
        /// The user gave no text, so it has to be here.
        case expected
        /// Only if something is being piped in. `jot today` alone shows the
        /// note, and must not sit waiting for a pipe nobody writes to.
        case ifPiped
    }

    struct Result: Equatable {
        var output = ""
        var errors = ""
        var code: Int32 = 0
    }

    var folder: NotesFolder
    var now = Date()
    var calendar = Calendar.current
    var locale = Locale.current
    /// Columns when a person is reading, nil when another program is.
    var width: Int?
    var readInput: (Input) -> Data?
    var link: CommandLink
    var version: String

    func run(_ arguments: [String]) -> Result {
        do {
            return try dispatch(arguments)
        } catch let failure as Failure {
            return Result(errors: "jot: \(failure.message)\n", code: failure.code.rawValue)
        } catch {
            return Result(errors: "jot: \(error.localizedDescription)\n", code: Failure.Code.notSaved.rawValue)
        }
    }

    private func dispatch(_ arguments: [String]) throws -> Result {
        guard let command = arguments.first else { return Result(output: Self.help) }
        let rest = Array(arguments.dropFirst())
        if rest == ["--help"] || rest == ["-h"] { return Result(output: Self.help) }
        switch command {
        case "new": return try new(rest)
        case "add": return try add(rest)
        case "today": return try today(rest)
        case "list": return try list(rest)
        case "show": return try show(rest)
        case "search": return try search(rest)
        case "install-cli": return try install(rest)
        case "help", "--help", "-h": return Result(output: Self.help)
        case "version", "--version": return Result(output: "jot \(version)\n")
        default:
            var message = "there is no command “\(Self.oneLine(command))”. Try `jot help`."
            // macOS has a `jot` of its own that prints numbers. A script that
            // meant that one has to be told where it is.
            if command.hasPrefix("-") || Double(command) != nil {
                message += " For the jot that comes with macOS, use /usr/bin/jot."
            }
            throw Failure(.usage, message)
        }
    }

    // MARK: - Writing

    private func new(_ arguments: [String]) throws -> Result {
        let (json, words) = try Self.options(before: arguments)
        let text = try self.text(words, usage: "jot new [text]")
        let (note, contents) = try folder.change { notes, _ in
            // Last, where the app puts a new one.
            let note = Note(text: text)
            notes.append(note)
            return note
        }
        return report(note, contents, json: json, "New note: \(Self.oneLine(note.title))")
    }

    private func add(_ arguments: [String]) throws -> Result {
        let (json, words) = try Self.options(before: arguments)
        guard let name = words.first else { throw Self.usage("jot add <note> [text]") }
        let text = try self.text(Array(words.dropFirst()), usage: "jot add <note> [text]")
        let (note, contents) = try folder.change { notes, downloading in
            let at = try Self.find(name, in: notes, downloading: downloading)
            notes[at].text = Self.appending(text, to: notes[at].text)
            return notes[at]
        }
        return report(note, contents, json: json, "Added to: \(Self.oneLine(note.title))")
    }

    private func today(_ arguments: [String]) throws -> Result {
        let (json, words) = try Self.options(before: arguments)
        let day = DailyNote.key(for: now, calendar: calendar)
        var text: String?
        if !words.isEmpty {
            text = try self.text(words, usage: "jot today [text]")
        } else if let data = readInput(.ifPiped), !data.isEmpty {
            text = try Self.decode(data)
        }

        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            let contents = try folder.read()
            guard let at = contents.notes.firstIndex(where: { $0.daily == day }) else {
                guard contents.downloading == 0 else { throw Self.stillDownloading(contents.downloading, "today's may be among them") }
                throw Failure(.notFound, "there is no note for today yet. `jot today <text>` starts one.")
            }
            return show(at, contents, json: json)
        }
        var isNew = false
        let (note, contents) = try folder.change { notes, downloading in
            if let at = notes.firstIndex(where: { $0.daily == day }) {
                notes[at].text = Self.appending(text, to: notes[at].text)
                return notes[at]
            }
            // Not a second one for the same day.
            guard downloading == 0 else { throw Self.stillDownloading(downloading, "today's may be among them") }
            isNew = true
            let note = Note(text: Self.appending(text, to: DailyNote.text(for: now, calendar: calendar, locale: locale)), daily: day)
            notes.append(note)
            return note
        }
        return report(note, contents, json: json, (isNew ? "New note: " : "Added to: ") + Self.oneLine(note.title))
    }

    private func report(_ note: Note, _ contents: NotesFolder.Contents, json: Bool, _ message: String) -> Result {
        var result = Result(output: message + "\n", errors: Self.warning(contents))
        if json, let at = contents.notes.firstIndex(where: { $0.id == note.id }) {
            result.output = Self.encode(Item(contents, at, withText: true))
        }
        return result
    }

    /// `text` on a line of its own at the end, as the app adds a line.
    static func appending(_ text: String, to note: String) -> String {
        note.isEmpty || note.last?.isNewline == true ? note + text : note + "\n" + text
    }

    // MARK: - Reading

    private func list(_ arguments: [String]) throws -> Result {
        let (json, words) = try Self.options(among: arguments)
        guard words.isEmpty else { throw Self.usage("jot list [--json]") }
        let contents = try folder.read()
        var result = Self.partial(contents)
        if json {
            result.output = Self.encode(contents.notes.indices.map { Item(contents, $0) })
            return result
        }
        for (at, note) in contents.notes.enumerated() { result.output += line("\(at + 1)", Self.oneLine(note.title)) }
        if contents.notes.isEmpty, contents.downloading == 0 { result.errors += "No notes yet.\n" }
        return result
    }

    private func show(_ arguments: [String]) throws -> Result {
        let (json, words) = try Self.options(among: arguments)
        guard !words.isEmpty else { throw Self.usage("jot show <note> [--json]") }
        let contents = try folder.read()
        // A title can be typed without quotes: nothing else follows it here.
        return show(try Self.find(words.joined(separator: " "), in: contents.notes, downloading: contents.downloading), contents, json: json)
    }

    private func show(_ at: Int, _ contents: NotesFolder.Contents, json: Bool) -> Result {
        var output = json ? Self.encode(Item(contents, at, withText: true)) : contents.notes[at].text
        // The prompt would start on the last line. A file gets the exact text.
        if width != nil, output.last?.isNewline != true { output += "\n" }
        return Result(output: output, errors: Self.warning(contents))
    }

    private func search(_ arguments: [String]) throws -> Result {
        let (json, words) = try Self.options(among: arguments)
        let query = words.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { throw Self.usage("jot search <text> [--json]") }
        let contents = try folder.read()
        var matches: [Match] = []
        var result = Self.partial(contents)
        for (at, note) in contents.notes.enumerated() {
            for (number, text) in note.text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated()
            where text.range(of: query, options: .caseInsensitive) != nil {
                matches.append(Match(id: note.id, number: at + 1, title: note.title, line: number + 1, text: String(text)))
                result.output += line("\(at + 1)", Self.oneLine(note.title), "\(number + 1)",
                                      Self.oneLine(text.trimmingCharacters(in: .whitespaces)))
            }
        }
        if json { result.output = Self.encode(matches) }
        // As grep does, so that a script can ask.
        if matches.isEmpty, result.code == 0 { result.code = Failure.Code.notFound.rawValue }
        return result
    }

    /// What a list of notes starts from: a failure when some could not be
    /// looked at, so that a script does not take a part for the whole.
    private static func partial(_ contents: NotesFolder.Contents) -> Result {
        guard contents.downloading > 0 else { return Result(errors: warning(contents)) }
        return Result(errors: "jot: \(stillDownloading(contents.downloading, "this is not all of them").message)\n",
                      code: Failure.Code.busy.rawValue)
    }

    /// Fields with tabs between them, for `cut`. Cut to the window's width for
    /// a person, since a title can be a whole paragraph.
    private func line(_ fields: String...) -> String {
        guard let width else { return fields.joined(separator: "\t") + "\n" }
        let text = fields.joined(separator: "  ")
        return (text.count > width ? text.prefix(max(width - 1, 1)) + "…" : text) + "\n"
    }

    private func install(_ arguments: [String]) throws -> Result {
        guard arguments.count < 2, arguments.first?.hasPrefix("-") != true else {
            throw Self.usage("jot install-cli [folder, or folder/name]")
        }
        do {
            return Result(output: try link.install(at: arguments.first))
        } catch let problem as CommandLink.Problem {
            throw Failure(problem.isWriteFailure ? .notSaved : .usage, problem.message)
        }
    }

    // MARK: - Which note

    /// The one note `name` means: its id, its whole title, its number in
    /// `jot list`, or the start of its title. Throws when there are several,
    /// and never takes the likeliest. With notes still `downloading` only an id
    /// is sure: a title could fit one of those too, and they shift the numbers.
    static func find(_ name: String, in notes: [Note], downloading: Int = 0) throws -> Int {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw Failure(.usage, "which note? The name is empty.") }
        if let id = UUID(uuidString: name) {
            if let at = notes.firstIndex(where: { $0.id == id }) { return at }
            guard downloading == 0 else { throw stillDownloading(downloading, "that one may be among them") }
            throw Failure(.notFound, "no note has the id \(name).")
        }
        guard downloading == 0 else { throw stillDownloading(downloading, "“\(oneLine(name))” may be among them") }
        func same(_ title: String) -> Bool { title.compare(name, options: .caseInsensitive) == .orderedSame }

        var found = notes.indices.filter { same(notes[$0].title) }
        // Both a title and a number: which was meant is anybody's guess.
        if name.allSatisfy({ $0.isASCII && $0.isNumber }), let number = Int(name), notes.indices.contains(number - 1),
           !found.contains(number - 1) { found.append(number - 1) }
        if found.isEmpty {
            found = notes.indices.filter {
                notes[$0].title.range(of: name, options: [.caseInsensitive, .anchored]) != nil
            }
        }
        if found.count == 1 { return found[0] }
        guard !found.isEmpty else {
            throw Failure(.notFound, "no note is called “\(oneLine(name))”. `jot list` shows them all.")
        }
        let shown = found.sorted().prefix(20).map { "  \($0 + 1)  \(notes[$0].id)  \(oneLine(notes[$0].menuTitle))" }
        let more = found.count > 20 ? ["  and \(found.count - 20) more"] : []
        throw Failure(.ambiguous, (["“\(oneLine(name))” could be any of \(found.count) notes. Use the id:"] + shown + more)
            .joined(separator: "\n"))
    }

    private static func stillDownloading(_ count: Int, _ meaning: String) -> Failure {
        let notes = StorageProblem.downloading(count).message.dropLast()
        return Failure(.busy, "\(notes), and \(meaning). Try again in a moment.")
    }

    // MARK: - Arguments and input

    /// Options in front of text to be written. The text itself is taken as it
    /// is, since a note can well start with a dash.
    private static func options(before arguments: [String]) throws -> (json: Bool, words: [String]) {
        var json = false
        var words = arguments[...]
        while let first = words.first, first.hasPrefix("--") {
            // `---` is a rule in Markdown.
            if first != "--", first.dropFirst(2).first?.isLetter != true { break }
            words.removeFirst()
            if first == "--" { break }
            guard first == "--json" else { throw unknown(first) }
            json = true
        }
        return (json, Array(words))
    }

    /// Options anywhere, for commands that only read.
    private static func options(among arguments: [String]) throws -> (json: Bool, words: [String]) {
        let end = arguments.firstIndex(of: "--") ?? arguments.count
        let words = arguments[..<end].filter { $0 != "--json" }
        if let option = words.first(where: { $0.hasPrefix("--") }) { throw unknown(option) }
        return (words.count < end, words + arguments[end...].dropFirst())
    }

    private static func unknown(_ option: String) -> Failure {
        Failure(.usage, "there is no option \(oneLine(option)). Put -- before text that starts with dashes.")
    }

    private static func usage(_ line: String) -> Failure { Failure(.usage, "usage: \(line)") }

    /// The text to write: the arguments, or standard input when there are none
    /// or the only one is `-`.
    private func text(_ words: [String], usage: String) throws -> String {
        let text: String
        if words.isEmpty || words == ["-"] {
            text = try Self.decode(readInput(.expected) ?? Data())
        } else {
            text = words.joined(separator: " ")
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw Failure(.usage, "there is no text to write. Usage: \(usage), or pipe the text in.")
        }
        return text
    }

    private static func decode(_ data: Data) throws -> String {
        guard var text = String(data: data, encoding: .utf8) else {
            throw Failure(.usage, "the input is not text (UTF-8).")
        }
        // The line ending every program puts after its last line.
        if text.last?.isNewline == true { text.removeLast() }
        return text
    }

    // MARK: - Output

    private struct Item: Encodable {
        var id: UUID
        var number: Int
        var title: String
        var file: String?
        var pin: Int?
        var daily: String?
        var text: String?

        init(_ contents: NotesFolder.Contents, _ at: Int, withText: Bool = false) {
            let note = contents.notes[at]
            (id, number, title, pin, daily) = (note.id, at + 1, note.title, note.pin, note.daily)
            file = contents.store.fileURL(of: note.id)?.path
            text = withText ? note.text : nil
        }
    }

    private struct Match: Encodable {
        var id: UUID
        var number: Int
        var title: String
        var line: Int
        var text: String
    }

    private static func encode<T: Encodable>(_ value: T) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) + "\n" } ?? ""
    }

    private static func warning(_ contents: NotesFolder.Contents) -> String {
        contents.warning.map { "jot: \($0)\n" } ?? ""
    }

    /// Safe to put on one line. A title can hold tabs, and a note pasted from
    /// somewhere can hold codes that would drive the terminal.
    static func oneLine(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.map {
            CharacterSet.controlCharacters.contains($0) && $0 != "\u{200D}" || CharacterSet.newlines.contains($0) ? " " : $0
        }))
    }

    static let help = """
        jot: read and write your Jot notes from the command line. Jot need not be open.

          jot new [text]            start a note
          jot add <note> [text]     add a line at the end of a note
          jot today [text]          add to today's note, or show it
          jot list                  every note, numbered
          jot show <note>           print a note
          jot search <text>         every line that contains the text
          jot install-cli [place]   make `jot` work in every terminal
          jot version

        <note> is a title, the start of one, the number from `jot list`, or an id.
        If several notes fit, jot lists them and changes nothing.

        Without [text], or with -, the text is read from standard input:
          pbpaste | jot new
          make 2>&1 | tail -20 | jot add "Build log"

        --json, right after the command, gives JSON with ids and file names.
        -- ends the options, for text that starts with dashes.

        Exit codes: 0 done, 1 nothing found, 2 several notes fit, 64 wrong usage,
        69 notes can't be opened, 74 not saved, 75 busy or still downloading from
        iCloud, try again.

        JOT_NOTES_FILE=/some/folder/notes.json uses the notes in /some/folder instead.

        """
}
