import Foundation

// The rules for tied notes: what counts as the same website, folder or app,
// and which note wins. Nothing here asks macOS anything; see ContextReader for
// that and TiedNotes for the part the app calls.

/// What the user is in the middle of, as far as Jot was able to find out.
struct ContextSituation: Equatable {
    var appID: String?
    /// Already through `ContextWebsite.normalise`.
    var host: String?
    /// Already through `ContextFolder.resolve`.
    var folder: String?
}

/// One note's tie set, moved or removed (nil).
struct ContextChange: Equatable {
    var noteID: UUID
    var context: NoteContext?
}

// MARK: - Websites

enum ContextWebsite {
    /// The tie for a page's address, or nil when the page is not a website:
    /// file:, about:, chrome: and the like, a new tab, or this Mac itself.
    static func context(forAddress address: String) -> NoteContext? {
        guard let separator = address.range(of: "://"),
              ["http", "https"].contains(address[..<separator.lowerBound].lowercased()),
              let host = parse(address[separator.upperBound...])
        else { return nil }
        return NoteContext(kind: .website, value: host.value, label: host.label)
    }

    /// One spelling for a bare host, so that a tie written by hand in the
    /// index as `www.GitHub.com` still matches.
    static func normalise(_ host: String) -> String? { parse(host[...])?.value }

    /// `rest` is an address without its scheme. Everything from the first
    /// slash on is cut before parsing: the page someone is reading is none of
    /// Jot's business, and an odd query can't make the host unreadable.
    private static func parse(_ rest: Substring) -> (value: String, label: String)? {
        let authority = rest.prefix { !"/?#\\".contains($0) }
        guard let parts = URLComponents(string: "https://" + authority),
              // `encodedHost` turns münchen.de into xn--mnchen-3ya.de, which is
              // what browsers report; `host` turns it back for reading.
              let value = tidy(parts.encodedHost), !isThisMac(value)
        else { return nil }
        return (value, tidy(parts.host) ?? value)
    }

    private static func tidy(_ raw: String?) -> String? {
        guard var host = raw?.lowercased() else { return nil }
        while host.hasSuffix(".") { host.removeLast() }
        // Not for www.com, where it would leave only "com".
        if host.hasPrefix("www."), host.dropFirst(4).contains(".") { host.removeFirst(4) }
        return host.isEmpty ? nil : host
    }

    /// localhost is whichever project happens to be running today, so a note
    /// tied to it would turn up in the wrong one.
    private static func isThisMac(_ host: String) -> Bool {
        if host == "localhost" || host.hasSuffix(".localhost") { return true }
        if host == "[::1]" || host == "0.0.0.0" { return true }
        return host.hasPrefix("127.") && host.allSatisfy { $0.isNumber || $0 == "." }
    }
}

// MARK: - Folders

enum ContextFolder {
    static func context(forPath path: String) -> NoteContext? {
        guard let resolved = resolve(path) else { return nil }
        let name = (resolved as NSString).lastPathComponent
        return NoteContext(kind: .folder, value: resolved, label: name)
    }

    /// One spelling for a path, without looking at the disk: `~` expanded,
    /// no trailing slash, no `.` or `..`. Nil for anything not absolute.
    static func normalise(_ path: String) -> String? {
        let expanded = (path as NSString).expandingTildeInPath
        guard expanded.hasPrefix("/") else { return nil }
        var parts: [Substring] = []
        for part in expanded.split(separator: "/") where part != "." {
            if part == ".." { _ = parts.popLast() } else { parts.append(part) }
        }
        return "/" + parts.joined(separator: "/")
    }

    /// `normalise`, with symlinks followed so a folder reached two ways is one
    /// folder. Reads the disk, which can hang on a dead network drive: never
    /// call it on the main thread.
    static func resolve(_ path: String) -> String? {
        guard let path = normalise(path) else { return nil }
        return normalise(URL(fileURLWithPath: path).resolvingSymlinksInPath().path)
    }

    /// How many folders deep `ancestor` is when `folder` is it or is inside
    /// it, else nil. Compared folder by folder, so ~/Work does not claim
    /// ~/Workshop.
    static func depth(of ancestor: String, containing folder: String) -> Int? {
        let outer = ancestor.split(separator: "/")
        return folder.split(separator: "/").starts(with: outer) ? outer.count : nil
    }
}

// MARK: - Choosing

enum ContextRules {
    /// The note for what the user is doing: website, then folder, then app.
    ///
    /// A website matches its exact host. A note tied to github.com does not
    /// open on gist.github.com, because subdomains are so often separate
    /// things (docs.google.com and mail.google.com, two people's github.io
    /// pages) and telling the two cases apart needs a list Jot doesn't carry.
    ///
    /// For folders the deepest tied one wins. If two notes hold the same tie,
    /// which only an index edited by hand or a restored note can cause, the
    /// first in the list does.
    static func note(for situation: ContextSituation, in notes: [Note]) -> UUID? {
        func first(_ kind: NoteContext.Kind, _ value: String?) -> UUID? {
            guard let value else { return nil }
            return notes.first { note in
                guard let context = note.context, context.kind == kind else { return false }
                return key(context) == value
            }?.id
        }

        if let match = first(.website, situation.host) { return match }
        if let folder = situation.folder {
            var best: (id: UUID, depth: Int)?
            for note in notes {
                guard let context = note.context, context.kind == .folder, let path = key(context),
                      let depth = ContextFolder.depth(of: path, containing: folder)
                else { continue }
                if depth > best?.depth ?? -1 { best = (note.id, depth) }
            }
            if let best { return best.id }
        }
        return first(.app, situation.appID?.lowercased())
    }

    /// The changes that tie `noteID` to `context`: the same tie is taken off
    /// any other note first, so there is only ever one answer. Empty when the
    /// note no longer exists.
    static func changes(tying context: NoteContext, to noteID: UUID, in notes: [Note]) -> [ContextChange] {
        guard notes.contains(where: { $0.id == noteID }) else { return [] }
        let moved = notes.filter { $0.id != noteID && $0.context.map { isSame($0, context) } == true }
        return moved.map { ContextChange(noteID: $0.id, context: nil) }
            + [ContextChange(noteID: noteID, context: context)]
    }

    /// Whether two ties are to the same thing, whatever their labels say.
    static func isSame(_ a: NoteContext, _ b: NoteContext) -> Bool {
        guard a.kind == b.kind, let key = key(a) else { return false }
        return key == self.key(b)
    }

    private static func key(_ context: NoteContext) -> String? {
        switch context.kind {
        case .app: return context.value.lowercased()
        case .website: return ContextWebsite.normalise(context.value)
        case .folder: return ContextFolder.normalise(context.value)
        }
    }
}
