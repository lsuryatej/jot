import Combine
import Foundation

// The Cmd+K palette: what it lists, how typing narrows it, and what it
// remembers. No AppKit and no knowledge of the rest of the app; the shell
// hands in closures. The overlay is CommandPaletteView.swift.

// MARK: - Items

/// One thing the palette can do.
struct PaletteItem: Identifiable {
    enum Kind: Int {
        /// Also the order when two items match equally well. Commands come
        /// first because there are dozens of them and there may be thousands
        /// of notes: the other way round, notes would bury them.
        case command, extensionCommand, note, newNote
    }

    /// Stable between launches, since recents are stored by it.
    let id: String
    let kind: Kind
    let title: String
    var subtitle: String?
    var shortcut: String?
    /// Words that find this item without being in its title.
    var keywords: [String] = []
    /// False leaves the item out altogether.
    var isAvailable = true
    /// False for what should never sit under Return in an untouched palette.
    var isRemembered = true
    let run: () -> Void
}

/// What the shell supplies for one catalogue command.
struct PaletteAction {
    /// Replaces the catalogue's title when the wording follows state, such as
    /// "Stop Collecting Clipboard" or "Tie Note to GitHub".
    var title: String?
    var subtitle: String?
    var isAvailable: Bool
    var run: () -> Void

    init(title: String? = nil, subtitle: String? = nil, isAvailable: Bool = true, run: @escaping () -> Void) {
        self.title = title
        self.subtitle = subtitle
        self.isAvailable = isAvailable
        self.run = run
    }
}

enum CommandPalette {
    /// Titles are cut here for matching and display: a note's first line can
    /// be a whole pasted page.
    static let titleLength = 200

    /// Every catalogue command the shell has wired. One with no action is left
    /// out, so a command can be listed here before the feature behind it lands.
    static func commandItems(_ actions: [PaletteCommandID: PaletteAction]) -> [PaletteItem] {
        PaletteCommand.all.compactMap { command in
            guard let action = actions[command.id] else { return nil }
            return PaletteItem(
                id: command.id.rawValue, kind: .command, title: action.title ?? command.title,
                subtitle: action.subtitle, shortcut: command.shortcut,
                // "website" still finds what now reads "Tie Note to GitHub".
                keywords: command.keywords + (action.title == nil ? [] : [command.title]),
                isAvailable: action.isAvailable, isRemembered: command.isRemembered, run: action.run
            )
        }
    }

    /// Blank notes are left out: there is nothing in them to find.
    static func noteItems(_ notes: [Note], open: @escaping (UUID) -> Void) -> [PaletteItem] {
        let titled = notes.filter { !$0.isBlank }.map { (note: $0, title: String($0.title.prefix(titleLength))) }
        let uses = Dictionary(titled.map { ($0.title, 1) }, uniquingKeysWith: +)
        return titled.map { note, title in
            let id = note.id
            var item = PaletteItem(id: noteItemID(id), kind: .note, title: title) { open(id) }
            // Two notes called "Meeting" need something to tell them apart.
            item.subtitle = note.context.map { "Tied to \($0.label)" }
                ?? (uses[title, default: 0] > 1 ? secondLine(of: note.text) : nil)
            item.shortcut = note.pin.map { "⌘\($0)" }
            return item
        }
    }

    static func noteItemID(_ id: UUID) -> String { "note:\(id.uuidString)" }

    /// `infos` may name a command once per alias, as `ExtensionHost.commands`
    /// does; each is listed once.
    static func extensionItems(_ infos: [CommandInfo], run: @escaping (CommandInfo) -> Void) -> [PaletteItem] {
        var seen: Set<String> = []
        return infos
            .sorted { ($0.name, $0.extensionName) < ($1.name, $1.extensionName) }
            .compactMap { info in
                let id = "extension:\(info.extensionName)/\(info.name)"
                guard seen.insert(id).inserted else { return nil }
                return PaletteItem(
                    id: id, kind: .extensionCommand, title: "::\(info.name)",
                    subtitle: info.helpText.isEmpty ? info.extensionName : info.helpText,
                    keywords: info.aliases + [info.extensionName, "extension"]
                ) { run(info) }
            }
    }

    private static func secondLine(of text: String) -> String? {
        let lines = text.split(whereSeparator: \.isNewline).lazy
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return lines.dropFirst().first.map { String($0.prefix(titleLength)) }
    }
}

// MARK: - Matching

/// Text folded for matching: lower case, no accents, and no apostrophes or
/// ellipses, so "todays" finds "Today's Note" and "settings" is all of
/// "Settings…". Folded once when the palette opens, not on every keystroke.
struct PaletteText {
    let units: [UInt32]
    /// The character of the original each unit came from, for emphasis.
    let offsets: [Int]
    /// Where each word begins, as positions in `units`.
    let wordStarts: [Int]

    init(_ text: String) {
        var units: [UInt32] = []
        var offsets: [Int] = []
        units.reserveCapacity(text.utf8.count)
        offsets.reserveCapacity(text.utf8.count)
        for (offset, character) in text.enumerated() {
            if character == "'" || character == "’" || character == "…" { continue }
            if let ascii = character.asciiValue {
                let isUpper = ascii >= 65 && ascii <= 90
                units.append(UInt32(isUpper ? ascii + 32 : ascii))
                offsets.append(offset)
            } else {
                let folded = String(character).folding(
                    options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil
                )
                for scalar in folded.unicodeScalars {
                    units.append(scalar.value)
                    offsets.append(offset)
                }
            }
        }
        var starts: [Int] = []
        var previousIsWord = false
        for (index, unit) in units.enumerated() {
            let isWord = Self.isWord(unit)
            if isWord && !previousIsWord { starts.append(index) }
            previousIsWord = isWord
        }
        self.units = units
        self.offsets = offsets
        self.wordStarts = starts
    }

    private static func isWord(_ unit: UInt32) -> Bool {
        if unit < 128 { return (unit >= 97 && unit <= 122) || (unit >= 48 && unit <= 57) }
        guard let properties = Unicode.Scalar(unit)?.properties else { return false }
        return properties.isAlphabetic || properties.numericType != nil
    }

    fileprivate func has(_ needle: [UInt32], at start: Int) -> Bool {
        guard start + needle.count <= units.count else { return false }
        for index in needle.indices where units[start + index] != needle[index] { return false }
        return true
    }
}

/// What was typed, folded the same way as the titles.
struct PaletteQuery {
    let units: [UInt32]
    let words: [[UInt32]]
    /// `units` without the spaces, for initials and loose matches.
    let letters: [UInt32]

    init(_ text: String) {
        words = text.split(whereSeparator: \.isWhitespace).map { PaletteText(String($0)).units }.filter { !$0.isEmpty }
        units = Array(words.joined(separator: [32]))
        letters = Array(words.joined())
    }

    var isEmpty: Bool { units.isEmpty }
}

/// How well an item matches, and which characters of its title did it.
struct PaletteMatch: Equatable {
    let score: Int
    /// Character offsets into the title; empty when only a keyword matched.
    let offsets: [Int]

    /// The bands, best first. Nothing below moves an item out of its band.
    enum Band {
        static let exact = 1000, prefix = 900, wordStart = 800, wordsOutOfOrder = 780
        static let initials = 700, keyword = 680, keywordPrefix = 670, inside = 600, loose = 500
    }

    static func find(_ query: PaletteQuery, in title: PaletteText, keywords: [[UInt32]] = []) -> PaletteMatch? {
        let needle = query.units
        guard let first = needle.first else { return nil }

        func match(_ score: Int, at positions: some Sequence<Int>) -> PaletteMatch {
            var offsets: [Int] = []
            // One character can fold to several units, as ß does to ss.
            for position in positions where title.offsets[position] != offsets.last {
                offsets.append(title.offsets[position])
            }
            return PaletteMatch(score: score, offsets: offsets)
        }

        if title.has(needle, at: 0) {
            return match(needle.count == title.units.count ? Band.exact : Band.prefix, at: 0..<needle.count)
        }
        for start in title.wordStarts where title.has(needle, at: start) {
            return match(Band.wordStart, at: start..<(start + needle.count))
        }
        if query.words.count > 1, let found = eachWord(of: query, in: title) {
            return match(found.inOrder ? Band.wordStart - 1 : Band.wordsOutOfOrder, at: found.positions)
        }
        if let positions = initials(query.letters, in: title) {
            return match(Band.initials, at: positions)
        }
        if !keywords.isEmpty, let found = byKeyword(query, in: title, keywords: keywords) {
            return match(found.isWhole ? Band.keyword : Band.keywordPrefix, at: found.positions)
        }
        // One letter inside a word matches nearly everything. Scripts written
        // without spaces have no word starts to go by, so they are let through.
        if needle.count > 1 || first > 127 {
            var start = 1
            while start + needle.count <= title.units.count {
                if title.has(needle, at: start) { return match(Band.inside, at: start..<(start + needle.count)) }
                start += 1
            }
        }
        if let positions = loose(query.letters, in: title) {
            let gaps = positions[positions.count - 1] - positions[0] + 1 - positions.count
            return match(Band.loose - gaps, at: positions)
        }
        return nil
    }

    /// Every typed word begins a different word of the title: "app not" in
    /// "Sync to Apple Notes", or "note delete" in "Delete Note".
    private static func eachWord(of query: PaletteQuery, in title: PaletteText) -> (positions: [Int], inOrder: Bool)? {
        guard query.words.count <= title.wordStarts.count else { return nil }
        var used: [Int] = []
        for word in query.words {
            guard let start = title.wordStarts.first(where: { !used.contains($0) && title.has(word, at: $0) })
            else { return nil }
            used.append(start)
        }
        let positions = zip(used, query.words).flatMap { start, word in start..<(start + word.count) }
        return (positions.sorted(), used == used.sorted())
    }

    private static func initials(_ letters: [UInt32], in title: PaletteText) -> [Int]? {
        let starts = title.wordStarts
        guard letters.count > 1, letters.count <= starts.count else { return nil }
        for first in 0...(starts.count - letters.count) {
            let run = starts[first..<(first + letters.count)]
            if zip(run, letters).allSatisfy({ title.units[$0] == $1 }) { return Array(run) }
        }
        return nil
    }

    /// Every typed word begins a word of the title or a keyword, so both
    /// "dark" and "dark appearance" find Appearance.
    private static func byKeyword(
        _ query: PaletteQuery, in title: PaletteText, keywords: [[UInt32]]
    ) -> (positions: [Int], isWhole: Bool)? {
        var positions: [Int] = []
        var isWhole = true
        for word in query.words {
            if let start = title.wordStarts.first(where: { title.has(word, at: $0) }) {
                positions += start..<(start + word.count)
            } else if keywords.contains(word) {
                continue
            } else if word.count > 1, keywords.contains(where: { $0.starts(with: word) }) {
                isWhole = false
            } else {
                return nil
            }
        }
        return (Array(Set(positions)).sorted(), isWhole)
    }

    /// The letters in order with gaps, as in "chklst". It has to begin at a
    /// word and stay close together: without that, any few letters turn up
    /// somewhere in a long title and the list fills with noise.
    private static func loose(_ letters: [UInt32], in title: PaletteText) -> [Int]? {
        guard letters.count > 1 else { return nil }
        let reach = letters.count * 3 + 6
        var best: [Int]?
        for start in title.wordStarts where title.units[start] == letters[0] {
            let end = min(title.units.count, start + reach)
            var next = 1
            var position = start + 1
            while position < end, next < letters.count {
                if title.units[position] == letters[next] { next += 1 }
                position += 1
            }
            guard next == letters.count else { continue }
            // Walk back from the end, so the letters taken are the closest
            // together rather than the first ones met.
            var found = [Int](repeating: start, count: letters.count)
            var letter = letters.count - 1
            var back = position - 1
            while letter > 0 {
                if title.units[back] == letters[letter] { found[letter] = back; letter -= 1 }
                back -= 1
            }
            if best.map({ found.last! - found[0] < $0.last! - $0[0] }) ?? true { best = found }
        }
        return best
    }
}

// MARK: - Recents

/// The commands last run from the palette and the notes last looked at,
/// newest first. Kept as ids; one that no longer exists is just not shown.
final class PaletteRecents {
    static let limit = 20
    private static let commandsKey = "paletteRecentCommands"
    private static let notesKey = "paletteRecentNotes"

    private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    var commandIDs: [String] { defaults.stringArray(forKey: Self.commandsKey) ?? [] }
    var noteIDs: [String] { defaults.stringArray(forKey: Self.notesKey) ?? [] }

    func record(_ item: PaletteItem) {
        switch item.kind {
        case .command, .extensionCommand:
            if item.isRemembered { add(item.id, to: Self.commandsKey) }
        case .note:
            add(item.id, to: Self.notesKey)
        case .newNote:
            break
        }
    }

    /// Called whenever a note comes on screen, however it was reached: notes
    /// carry no dates, so this is the only record of which were recent.
    func noteShown(_ id: UUID) {
        add(CommandPalette.noteItemID(id), to: Self.notesKey)
    }

    private func add(_ id: String, to key: String) {
        let old = defaults.stringArray(forKey: key) ?? []
        guard old.first != id else { return }
        defaults.set(Array(([id] + old.filter { $0 != id }).prefix(Self.limit)), forKey: key)
    }
}

// MARK: - The open palette

/// One line of the list.
struct PaletteRow: Identifiable {
    let item: PaletteItem
    /// Characters of the title to emphasise.
    var matched: [Int] = []
    /// Set on the first row of a group, when the list is grouped.
    var header: String?

    var id: String { item.id }
}

/// The state of one opening of the palette. Built fresh each time from what
/// is available at that moment, then thrown away.
final class CommandPaletteModel: ObservableObject {
    static let recentCommandCount = 5
    static let recentNoteCount = 8
    /// Notes only. Commands are never cut: there are few of them, and one
    /// that matches but is not listed would look missing.
    static let noteLimit = 50
    /// Shown until there are enough recent commands, so a first Cmd+K is not
    /// an empty list. Only those that are wired and available appear.
    static let suggestions: [PaletteCommandID] = [.newNote, .todaysNote, .searchAllNotes, .toggleChecklist, .settings]

    @Published var query = "" {
        didSet { if query != oldValue { refresh() } }
    }
    @Published private(set) var rows: [PaletteRow] = []
    @Published private(set) var selection = GlobalSearchSelection(count: 0)

    private struct Entry {
        let item: PaletteItem
        let title: PaletteText
        let keywords: [[UInt32]]
        let recency: Int
    }

    private let entries: [Entry]
    private let recents: PaletteRecents
    private let currentNoteID: String?
    private let createNote: ((String) -> Void)?
    private var isFinished = false

    /// `currentNoteID` is the note already on screen, left out of the recent
    /// notes; pass nil in Screen Edge mode, where every note is. `createNote`
    /// gets the typed text; without it there is no "New note" row.
    init(
        items: [PaletteItem], recents: PaletteRecents, currentNoteID: UUID? = nil,
        createNote: ((String) -> Void)? = nil
    ) {
        self.recents = recents
        self.currentNoteID = currentNoteID.map(CommandPalette.noteItemID)
        self.createNote = createNote
        let order = Dictionary(
            (recents.commandIDs + recents.noteIDs).enumerated().map { ($1, $0) }, uniquingKeysWith: min
        )
        entries = items.filter(\.isAvailable).map { item in
            Entry(
                item: item, title: PaletteText(item.title),
                keywords: item.keywords.flatMap { PaletteQuery($0).words },
                recency: order[item.id] ?? .max
            )
        }
        refresh()
    }

    var typedText: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var selectedRow: PaletteRow? {
        selection.index.flatMap { rows.indices.contains($0) ? rows[$0] : nil }
    }

    func moveUp() { selection.moveUp(count: rows.count) }
    func moveDown() { selection.moveDown(count: rows.count) }
    func moveToFirst() { selection.reset(count: rows.count) }

    /// "New note" is always last, and this is the quick way to it.
    func moveToLast() {
        for _ in rows { selection.moveDown(count: rows.count) }
    }

    /// Records the choice and returns what to run once the palette is out of
    /// the way. Nil the second time, so a double click runs a command once.
    func choose(_ row: PaletteRow) -> (() -> Void)? {
        guard !isFinished else { return nil }
        isFinished = true
        recents.record(row.item)
        return row.item.run
    }

    private func refresh() {
        rows = typedText.isEmpty ? recentRows() : matchingRows()
        selection.reset(count: rows.count)
    }

    private func matchingRows() -> [PaletteRow] {
        let typed = typedText
        var found: [(entry: Entry, match: PaletteMatch, index: Int)] = []
        // Longer than any title is kept, so it can only be a new note.
        if typed.count <= CommandPalette.titleLength {
            let query = PaletteQuery(typed)
            for (index, entry) in entries.enumerated() {
                if let match = PaletteMatch.find(query, in: entry.title, keywords: entry.keywords) {
                    found.append((entry, match, index))
                }
            }
        }
        // Loose matches are for abbreviations. Once something really contains
        // what was typed they are noise: "new" is not after "Move Note Down".
        if found.contains(where: { $0.match.score > PaletteMatch.Band.initials }) {
            found.removeAll { $0.match.score <= PaletteMatch.Band.loose }
        }
        found.sort { a, b in
            if a.match.score != b.match.score { return a.match.score > b.match.score }
            if a.entry.recency != b.entry.recency { return a.entry.recency < b.entry.recency }
            if a.entry.item.kind != b.entry.item.kind { return a.entry.item.kind.rawValue < b.entry.item.kind.rawValue }
            if a.entry.title.units.count != b.entry.title.units.count {
                return a.entry.title.units.count < b.entry.title.units.count
            }
            return a.index < b.index
        }
        var rows: [PaletteRow] = []
        var notes = 0
        for (entry, match, _) in found {
            if entry.item.kind == .note {
                notes += 1
                if notes > Self.noteLimit { continue }
            }
            rows.append(PaletteRow(item: entry.item, matched: match.offsets))
        }
        if let createNote {
            rows.append(PaletteRow(item: PaletteItem(id: "new-note", kind: .newNote, title: "New note: \(typed)") {
                createNote(typed)
            }))
        }
        return rows
    }

    private func recentRows() -> [PaletteRow] {
        let commands = entries.filter { $0.item.kind != .note && $0.item.isRemembered }
        var chosen = commands.filter { $0.recency != .max }.sorted { $0.recency < $1.recency }.map(\.item)
        for id in Self.suggestions where !chosen.contains(where: { $0.id == id.rawValue }) {
            if let entry = commands.first(where: { $0.item.id == id.rawValue }) { chosen.append(entry.item) }
        }
        // Notes nobody has opened since this began keeping track come after
        // the ones that were, newest first: new notes go on the end.
        let notes = entries.enumerated()
            .filter { $1.item.kind == .note && $1.item.id != currentNoteID }
            .sorted { ($0.element.recency, -$0.offset) < ($1.element.recency, -$1.offset) }
            .map(\.element.item)
        return group("Commands", chosen.prefix(Self.recentCommandCount))
            + group("Recent Notes", notes.prefix(Self.recentNoteCount))
    }

    private func group(_ header: String, _ items: ArraySlice<PaletteItem>) -> [PaletteRow] {
        items.enumerated().map { PaletteRow(item: $1, header: $0 == 0 ? header : nil) }
    }
}

// MARK: - What is drawn and spoken

enum PaletteLabel {
    /// The first matched character is kept within this many of the start.
    private static let lead = 24

    /// The title with its matched characters strongly emphasised, which
    /// SwiftUI's `Text` draws bold. A match far along is brought forward, or
    /// a one-line row would cut it off.
    static func emphasised(_ title: String, _ matched: [Int]) -> AttributedString {
        var cut = 0
        if let first = matched.first, first > lead * 2 { cut = first - lead }
        let shown = Set(matched)
        var result = AttributedString(cut > 0 ? "…" : "")
        var run = ""
        var runIsMatched = false
        func close() {
            guard !run.isEmpty else { return }
            var piece = AttributedString(run)
            if runIsMatched { piece.inlinePresentationIntent = .stronglyEmphasized }
            result += piece
            run = ""
        }
        for (offset, character) in title.enumerated() where offset >= cut {
            if shown.contains(offset) != runIsMatched {
                close()
                runIsMatched.toggle()
            }
            run.append(character)
        }
        close()
        return result
    }

    /// What VoiceOver says for a row: the title, what kind of thing it is
    /// where that is not plain from the title, and the shortcut in words.
    static func spoken(_ item: PaletteItem) -> String {
        var parts = [inWords(item.title)]
        switch item.kind {
        case .note: parts.append("note")
        case .extensionCommand: parts.append("extension command")
        case .command, .newNote: break
        }
        if let subtitle = item.subtitle { parts.append(subtitle) }
        if let shortcut = item.shortcut { parts.append(inWords(shortcut)) }
        return parts.joined(separator: ", ")
    }

    static func announcement(_ item: PaletteItem, position: Int, count: Int) -> String {
        "\(spoken(item)), \(position + 1) of \(count)"
    }

    /// "⇧⌘⌫" as "Shift Command Delete". Text without these symbols is
    /// returned as it was.
    static func inWords(_ text: String) -> String {
        let names: [Character: String] = [
            "⌃": "Control", "⌥": "Option", "⇧": "Shift", "⌘": "Command", "⌫": "Delete", "↩": "Return",
            "←": "Left Arrow", "→": "Right Arrow", "↑": "Up Arrow", "↓": "Down Arrow",
        ]
        guard text.contains(where: { "⌃⌥⇧⌘".contains($0) }) else { return text }
        var words = ""
        for character in text {
            guard let name = names[character] else { words.append(character); continue }
            if let last = words.last, last != " " { words.append(" ") }
            words += name + " "
        }
        return words.trimmingCharacters(in: .whitespaces)
    }
}
