import Foundation

// Parses `jot://` automation URLs (Raycast, Alfred, Shortcuts, shell `open`).
//
// This file is deliberately pure Foundation: it only turns a URL into a value.
// Acting on the command (making a note, showing the panel, opening the
// callback) belongs to the app delegate, so the parser can be tested with
// plain swiftc and can never have a side effect of its own.
//
// Any web page can fire a URL scheme, so the vocabulary is intentionally
// non-destructive: `new` and `append` add text the user can undo or delete,
// and there is no overwrite or delete action at all.

/// One action a `jot://` URL asks for.
enum URLCommand: Equatable {
    /// `jot://new?text=…`. A nil text opens a blank new note.
    case new(text: String?)
    /// `jot://append?text=…`. Appends to the current note; text is never empty.
    case append(text: String)
    /// `jot://show`. Brings the panel up without toggling it away.
    case show
    /// `jot://today?text=…`. Opens the note for today, making it if there is
    /// none, and adds any text to its end.
    case today(text: String?)
    /// `jot://toggle`. Same as the global hotkey.
    case toggle
    /// `jot://search?q=…`. Opens global search prefilled with the query.
    case search(query: String)
    /// `jot://open?index=N`. Stored 1-based, exactly as written in the URL,
    /// so the handler is the single place that converts to an array index.
    case open(index: Int)
}

/// A parsed command plus the optional x-callback-url `x-success` target, which
/// the handler opens once the command has run.
struct ParsedURLCommand: Equatable {
    let command: URLCommand
    let successCallback: URL?
}

extension URLCommand {
    /// Upper bound on any text parameter, in Swift characters. A URL can carry
    /// megabytes; capping here keeps a hostile or runaway link from stuffing
    /// a note (and the undo stack) with something the editor chokes on.
    static let maxTextLength = 100_000

    /// Callback schemes we refuse to open. `file` could launch a local
    /// document or app, `javascript` and `data` are script vectors in a
    /// browser, and `jot` would let a URL call itself in a loop.
    private static let blockedCallbackSchemes: Set<String> = ["file", "javascript", "data", "jot"]

    /// Returns nil for anything that is not a well-formed Jot command: wrong
    /// scheme, unknown action, missing or invalid required parameters, or
    /// oversized text. A bad `x-success` does not fail the command; it is
    /// dropped, because the user's text matters more than the round trip.
    static func parse(_ url: URL) -> ParsedURLCommand? {
        guard url.scheme?.lowercased() == "jot",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { return nil }

        // `jot://new` puts the action in the host. Some clients build
        // `jot:///new` (empty host, action as the first path component);
        // accept that too rather than failing silently.
        var action = (components.host ?? "").lowercased()
        if action.isEmpty {
            action = components.path
                .split(separator: "/", omittingEmptySubsequences: true)
                .first.map { $0.lowercased() } ?? ""
        }

        // URLComponents percent-decodes values but leaves `+` alone. That is
        // the right call here: x-callback-url clients (Shortcuts, Raycast)
        // encode spaces as %20, and treating `+` as a space would corrupt
        // literal plus signs in math lines like "2+2".
        // When a name repeats, the first occurrence wins.
        var params: [String: String] = [:]
        for item in components.queryItems ?? [] {
            let name = item.name.lowercased()
            if params[name] == nil { params[name] = item.value ?? "" }
        }

        // Every text-bearing parameter shares the cap, including the query.
        for key in ["text", "q", "query"] {
            if let value = params[key], value.count > maxTextLength { return nil }
        }

        let command: URLCommand
        switch action {
        case "new":
            let text = params["text"]
            command = .new(text: (text?.isEmpty ?? true) ? nil : text)
        case "today":
            let text = params["text"]?.trimmingCharacters(in: .whitespacesAndNewlines)
            command = .today(text: (text?.isEmpty ?? true) ? nil : params["text"])
        case "append":
            // Appending nothing (or only whitespace) would just add a stray
            // newline to the current note, so reject it as a no-op.
            guard let text = params["text"],
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { return nil }
            command = .append(text: text)
        case "search":
            guard let query = params["q"] ?? params["query"], !query.isEmpty else { return nil }
            command = .search(query: query)
        case "open":
            guard let raw = params["index"], let index = Int(raw), index >= 1 else { return nil }
            command = .open(index: index)
        case "show":
            command = .show
        case "toggle":
            command = .toggle
        default:
            return nil
        }

        return ParsedURLCommand(command: command, successCallback: callback(from: params["x-success"]))
    }

    /// Only absolute URLs with an allowed scheme survive; anything else
    /// becomes nil so the handler has nothing dangerous to open.
    private static func callback(from raw: String?) -> URL? {
        guard let raw, !raw.isEmpty,
              let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(), !scheme.isEmpty,
              !blockedCallbackSchemes.contains(scheme)
        else { return nil }
        return url
    }
}
