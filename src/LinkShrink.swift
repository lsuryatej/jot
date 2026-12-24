import Foundation

/// A long URL found in a note, and the portion of it worth keeping visible.
struct LinkMatch: Equatable {
    /// The whole URL, exactly as it appears in the note's text.
    let range: NSRange
    /// The host, minus a leading "www.", shown even when the rest is hidden.
    let displayRange: NSRange
}

/// Finds URLs worth collapsing to just their domain.
///
/// The note's text never changes: this only says which ranges a renderer
/// should keep visible versus fold away, the same distinction the checklist
/// marker and image-markdown styling already draw between "in the file" and
/// "drawn on screen".
enum LinkShrink {
    /// Below this, hiding the scheme and path isn't worth doing, there's
    /// nothing meaningfully long to collapse.
    static let minimumHiddenLength = 12

    /// One detector for the life of the app: building an NSDataDetector is
    /// not free, and this runs on every keystroke.
    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    /// Every collapsible link in `text`, or only those inside `range` when
    /// given (used to rescan just the paragraph an edit touched).
    static func matches(in text: String, range: NSRange? = nil) -> [LinkMatch] {
        guard let detector else { return [] }
        let ns = text as NSString
        var results: [LinkMatch] = []
        let scan = range ?? NSRange(location: 0, length: ns.length)

        // One line at a time: given several garbled lines in one call,
        // NSDataDetector sometimes misses a link it finds in the line alone,
        // and a reopened note must fold the same links as one being typed in.
        ns.enumerateSubstrings(in: scan, options: [.byLines, .substringNotRequired]) { _, _, line, _ in
            detector.enumerateMatches(in: text, range: line) { result, _, _ in
                guard let result, let url = result.url, var host = url.host, !host.isEmpty else { return }
                if host.lowercased().hasPrefix("www.") { host = String(host.dropFirst(4)) }

                // NSDataDetector keeps a trailing "?" that almost always ends the
                // sentence ("did you see example.com/x?"); a real query has text after it.
                var range = result.range
                while range.length > 0, ns.character(at: NSMaxRange(range) - 1) == 63 { range.length -= 1 }

                let full = ns.substring(with: range)
                guard let hostRange = full.range(of: host, options: .caseInsensitive) else { return }
                let hostNSRange = NSRange(hostRange, in: full)
                let displayRange = NSRange(
                    location: range.location + hostNSRange.location,
                    length: hostNSRange.length
                )

                guard range.length - displayRange.length >= minimumHiddenLength else { return }
                results.append(LinkMatch(range: range, displayRange: displayRange))
            }
        }

        return results
    }

    /// `old` brought up to date after one edit, rescanning only the lines the
    /// edit touched instead of the whole note.
    ///
    /// Safe because a detected link never spans a line break: a match is
    /// either wholly on the touched lines (rescanned), wholly before them
    /// (unchanged) or wholly after them (shifted by `delta`). Scanning the
    /// whole note with NSDataDetector on every keystroke was the largest
    /// single cost of typing in a long note.
    ///
    /// `editedRange` is in the new text's coordinates, as NSTextStorage
    /// reports it; `delta` is the change in length.
    static func updating(_ old: [LinkMatch], in text: String, editedRange: NSRange, delta: Int) -> [LinkMatch] {
        let ns = text as NSString
        guard editedRange.location <= ns.length else { return matches(in: text) }
        let clampedEdit = NSRange(location: editedRange.location,
                                  length: min(editedRange.length, ns.length - editedRange.location))
        // The lines the edit's characters sit on, plus the line that starts
        // where the edit ends: an edit ending in a newline turns the rest of
        // the old line into a new line of its own, which must be rescanned
        // too (found by the randomized test in tests/LongNoteTests.swift).
        let touched = NSUnionRange(
            ns.lineRange(for: clampedEdit),
            ns.lineRange(for: NSRange(location: NSMaxRange(clampedEdit), length: 0))
        )
        let oldEditEnd = NSMaxRange(editedRange) - delta   // where the edit ended in the old text
        var kept: [LinkMatch] = []
        for match in old {
            if NSMaxRange(match.range) <= touched.location {
                kept.append(match)
            } else if match.range.location >= oldEditEnd {
                let shifted = LinkMatch(
                    range: NSRange(location: match.range.location + delta, length: match.range.length),
                    displayRange: NSRange(location: match.displayRange.location + delta, length: match.displayRange.length)
                )
                if shifted.range.location >= NSMaxRange(touched) { kept.append(shifted) }
            }
        }
        kept.append(contentsOf: matches(in: text, range: touched))
        return kept.sorted { $0.range.location < $1.range.location }
    }
}

// MARK: - Opening

extension LinkShrink {
    /// The schemes Cmd+click will hand to the system. Anything else, `file:`
    /// and app-specific schemes above all, could launch or reveal something
    /// local from a line of pasted text, so it is never opened silently.
    static let openableSchemes: Set<String> = ["http", "https", "mailto"]

    static func isSafeToOpen(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return openableSchemes.contains(scheme)
    }

    /// Any link covering `index`, shrunk or not, with the URL the data
    /// detector resolved for it: a bare `example.com` comes back as http, an
    /// email address as mailto. Same trailing-`?` trim as `matches(in:)`.
    static func link(containing index: Int, in text: String) -> (range: NSRange, url: URL)? {
        let ns = text as NSString
        guard index >= 0, index < ns.length,
              let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        else { return nil }
        let line = ns.lineRange(for: NSRange(location: index, length: 0))
        var found: (NSRange, URL)?
        detector.enumerateMatches(in: text, range: line) { result, _, stop in
            guard let result, let detected = result.url else { return }
            var range = result.range
            var trimmed = false
            while range.length > 0, ns.character(at: NSMaxRange(range) - 1) == 63 {
                range.length -= 1
                trimmed = true
            }
            guard NSLocationInRange(index, range) else { return }
            // Re-derive the URL when a `?` came off, so what opens is what
            // shows as the link.
            // A scheme-less link (`example.com?`, `me@example.com?`) rebuilds
            // without its scheme, which `isSafeToOpen` refuses; trim the
            // detector's own URL instead so it keeps http or mailto.
            var url = detected
            if trimmed {
                if let rebuilt = URL(string: ns.substring(with: range)), rebuilt.scheme != nil {
                    url = rebuilt
                } else {
                    var absolute = detected.absoluteString
                    while absolute.hasSuffix("?") { absolute.removeLast() }
                    url = URL(string: absolute) ?? detected
                }
            }
            found = (range, url)
            stop.pointee = true
        }
        return found
    }
}
