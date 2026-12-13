import Foundation

/// A deleted note, kept so it can be put back.
///
/// Deleting used to remove a note outright, leaving only the rolling
/// `Backups/` copies, which a person has to dig out by hand. Keeping the whole
/// `Note` (not just its text) means a restore brings back the same id, font and
/// card height, so Apple Notes sync and per-note settings pick up where they
/// left off.
struct TrashedNote: Codable, Equatable, Identifiable {
    var note: Note
    var deletedAt: Date
    /// Where the note sat when it was deleted. A restore re-inserts at
    /// `min(originalIndex, notes.count)`, so the note lands back near its
    /// neighbours rather than at the end.
    var originalIndex: Int

    var id: UUID { note.id }
}

/// How long trashed notes are kept before they are purged.
///
/// 30 days is the default because that is what macOS Notes does, so it is the
/// window people already expect "Recently Deleted" to mean.
enum TrashRetention: String, CaseIterable {
    case week, month, quarter, never

    static let `default`: TrashRetention = .month

    /// Nil means keep forever.
    var days: Int? {
        switch self {
        case .week: return 7
        case .month: return 30
        case .quarter: return 90
        case .never: return nil
        }
    }

    var title: String {
        switch self {
        case .week: return "After 7 Days"
        case .month: return "After 30 Days"
        case .quarter: return "After 90 Days"
        case .never: return "Never"
        }
    }
}

/// File-backed persistence for deleted notes, in `trash.json` beside
/// `notes.json`.
///
/// A separate file rather than a `deletedAt` flag inside `notes.json`: the
/// notes file format stays untouched, so an older Jot build reading the same
/// directory sees exactly the notes it expects and never resurrects deleted
/// ones it does not know to hide.
///
/// The list logic lives in pure static helpers that take and return arrays,
/// so capping, replacing and purging are testable without touching disk.
struct TrashStore {
    let fileURL: URL

    /// Oldest items are dropped past this. The trash is a safety net, not an
    /// archive, and an unbounded file would be rewritten in full on every
    /// delete.
    static let capacity = 200

    init(fileURL: URL = TrashStore.defaultFileURL()) {
        self.fileURL = fileURL
    }

    /// `trash.json` in the same directory as `notes.json`. Deriving it from
    /// `NoteStore.defaultFileURL()` means the `JOT_NOTES_FILE` override
    /// redirects the trash too, so a test run can never write into real data.
    static func defaultFileURL() -> URL {
        NoteStore.defaultFileURL()
            .deletingLastPathComponent()
            .appendingPathComponent("trash.json", isDirectory: false)
    }

    /// Loads trashed notes, newest first.
    ///
    /// A missing or empty file is an empty trash. A file that will not decode
    /// is moved aside rather than ignored: the next save would otherwise write
    /// over it, and those bytes are somebody's deleted notes.
    func load() -> [TrashedNote] {
        guard let data = try? Data(contentsOf: fileURL), !data.isEmpty else { return [] }
        if let items = try? Self.decoder.decode([TrashedNote].self, from: data) {
            return Self.sortedNewestFirst(items)
        }
        quarantineUnreadableFile()
        return []
    }

    /// Writes atomically, so an interrupted save cannot truncate the file.
    /// False when the write failed: callers that are about to drop the only
    /// other copy of a note need to know.
    @discardableResult
    func save(_ items: [TrashedNote]) -> Bool {
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let data = try Self.encoder.encode(items)
            try data.write(to: fileURL, options: .atomic)
            return true
        } catch {
            NSLog("Jot: failed to save trash to \(fileURL.path): \(error)")
            return false
        }
    }

    // MARK: - Pure helpers

    /// Returns `items` with `note` added at the front.
    ///
    /// Blank notes are not added: there is nothing to recover, and they would
    /// crowd real notes out of the cap. Re-trashing a note already in the
    /// trash (restore, then delete again) replaces the old entry, so one note
    /// never appears twice.
    static func adding(_ note: Note, at index: Int, now: Date, to items: [TrashedNote]) -> [TrashedNote] {
        guard !note.isBlank else { return items }
        let entry = TrashedNote(note: note, deletedAt: now, originalIndex: index)
        let rest = items.filter { $0.id != note.id }
        let result = sortedNewestFirst([entry] + rest)
        return Array(result.prefix(capacity))
    }

    /// Drops items deleted longer ago than the retention window. An item
    /// exactly at the boundary is kept; `.never` keeps everything.
    static func purged(_ items: [TrashedNote], retention: TrashRetention, now: Date) -> [TrashedNote] {
        guard let days = retention.days else { return items }
        let cutoff = now.addingTimeInterval(-Double(days) * 86_400)
        return items.filter { $0.deletedAt >= cutoff }
    }

    static func removing(id: UUID, from items: [TrashedNote]) -> [TrashedNote] {
        items.filter { $0.id != id }
    }

    // MARK: - Private

    /// Stable sort, so items with the same timestamp keep their order and the
    /// just-added entry (placed first) stays first.
    private static func sortedNewestFirst(_ items: [TrashedNote]) -> [TrashedNote] {
        items.enumerated()
            .sorted { lhs, rhs in
                lhs.element.deletedAt != rhs.element.deletedAt
                    ? lhs.element.deletedAt > rhs.element.deletedAt
                    : lhs.offset < rhs.offset
            }
            .map(\.element)
    }

    /// Renames an undecodable file to `trash.unreadable-<stamp>.json`, the
    /// same treatment `NoteStore` gives `notes.json`. Only the trash file is
    /// touched; `notes.json` is never involved in a trash failure.
    private func quarantineUnreadableFile() {
        let directory = fileURL.deletingLastPathComponent()
        let stamp = Self.timestampFormatter.string(from: Date())
        var destination = directory.appendingPathComponent("trash.unreadable-\(stamp).json")

        // Two bad loads inside the same second must not overwrite each other.
        if FileManager.default.fileExists(atPath: destination.path) {
            let suffix = UUID().uuidString.prefix(8)
            destination = directory.appendingPathComponent("trash.unreadable-\(stamp)-\(suffix).json")
        }

        do {
            try FileManager.default.moveItem(at: fileURL, to: destination)
            NSLog("Jot: \(fileURL.path) did not decode; kept the original at \(destination.path)")
        } catch {
            NSLog("Jot: \(fileURL.path) did not decode and could not be moved aside: \(error)")
        }
    }

    /// Default date strategy (seconds since the reference date, as a Double)
    /// because it round-trips exactly; ISO 8601 drops sub-second precision,
    /// which would make a saved entry compare unequal to the one in memory.
    private static let encoder = JSONEncoder()
    private static let decoder = JSONDecoder()

    private static let timestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter
    }()
}
