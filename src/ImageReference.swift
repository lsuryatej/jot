import Foundation

/// An inline image reference found in note text.
struct ImageReference: Equatable {
    /// Display width in points. Nil means "use the natural size, capped".
    var width: CGFloat?
    /// Path relative to the attachments directory.
    var path: String
    /// Range of the whole `![320](path)` run within its line.
    var range: NSRange
}

/// Images live as files; notes keep a markdown reference to them.
///
/// The alternative was putting NSTextAttachments into the text storage, which
/// would mean the document is no longer the thing on disk — and this app has
/// already lost notes once to a mismatch between the two. A markdown line is
/// still something you can read in `cat`, and it is the same syntax Obsidian
/// uses, so exported notes keep working.
///
/// Only the parsing is here, free of AppKit, because naming a note's file
/// needs it and the command-line tool has no app to link. Loading and saving
/// the images themselves is in `Attachments.swift`.
enum Attachments {
    static let directoryName = "Attachments"

    /// `![320](Attachments/uuid.png)` — a numeric alt text is a display width,
    /// matching Obsidian's convention.
    private static let pattern = try? NSRegularExpression(
        pattern: "!\\[([0-9]*)\\]\\(([^)]+)\\)"
    )

    static func references(in line: String) -> [ImageReference] {
        guard let pattern else { return [] }
        let ns = line as NSString
        return pattern.matches(in: line, range: NSRange(location: 0, length: ns.length)).map { match in
            let widthText = ns.substring(with: match.range(at: 1))
            return ImageReference(
                width: widthText.isEmpty ? nil : CGFloat(Double(widthText) ?? 0),
                path: ns.substring(with: match.range(at: 2)),
                range: match.range
            )
        }
    }

    static func markdown(path: String, width: CGFloat?) -> String {
        let widthText = width.map { String(Int($0.rounded())) } ?? ""
        return "![\(widthText)](\(path))"
    }

    /// Rewrites the width of the reference at `range` without disturbing
    /// anything else on the line.
    static func settingWidth(_ width: CGFloat, on line: String, at range: NSRange) -> String? {
        let ns = line as NSString
        guard range.location >= 0, range.location + range.length <= ns.length else { return nil }
        let existing = references(in: ns.substring(with: range))
        guard let reference = existing.first else { return nil }
        return ns.replacingCharacters(
            in: range,
            with: markdown(path: reference.path, width: max(48, width))
        )
    }
}
